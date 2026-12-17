#!/usr/bin/env bash
# ABOUTME: Tests for cs's settings files: cs -config list|get|set|unset, the loader every reader runs,
# ABOUTME: its precedence (shell > session > machine > default), its deliveries and the readers that see a file value

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/test_lib.sh
source "$SCRIPT_DIR/test_lib.sh"

REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
HOOKS="$REPO/hooks"
SL="$REPO/bin/cs-statusline"

# Each test starts from no CS_* setting at all: the files are what is under
# test, and a value the runner exported would pin the key above them. Every
# case seeds its own files under its own HOME. The harness's own names stay:
# a cs session exports CS_BIN, and the loop would otherwise drop the binary
# under test and the ps stub with it.
setup() {
    local _v
    while IFS='=' read -r _v _; do
        case "$_v" in
            CS_BIN|CS_PS_BIN|CS_PS_STUB) ;;
            CS_*|CLAUDE_SESSION_*|CLAUDE_CODE_ENABLE_*|COLORFGBG|COLORTERM|TERM_PROGRAM|ITERM_PROFILE|NO_COLOR) unset "$_v" 2>/dev/null || true ;;
        esac
    done < <(env)
    TEST_TMPDIR="$(make_temp_dir test_config)"
    export HOME="$TEST_TMPDIR/home"
    mkdir -p "$HOME"
    unset XDG_CONFIG_HOME
    export CS_SESSIONS_ROOT="$TEST_TMPDIR/sessions"
    mkdir -p "$CS_SESSIONS_ROOT"
    export CS_TRANSCRIPTS_DIR="$TEST_TMPDIR/claude-projects"
    mkdir -p "$CS_TRANSCRIPTS_DIR"
    export TERM=xterm-256color
    MCFG="$HOME/.config/cs/config"
}

teardown() {
    if [ -n "$TEST_TMPDIR" ] && [ -d "$TEST_TMPDIR" ]; then
        chmod -R u+rwx "$TEST_TMPDIR" 2>/dev/null || true
        rm -rf "$TEST_TMPDIR"
    fi
}

# cs with colour escapes dropped from both streams, stdout then stderr.
cs_plain() {
    "$CS_BIN" "$@" 2>&1 | sed "s/$(printf '\033')\[[0-9;]*m//g"
    return "${PIPESTATUS[0]}"
}

machine_cfg() {  # line...
    mkdir -p "$HOME/.config/cs"
    printf '%s\n' "$@" > "$MCFG"
}

session_cfg() {  # session_dir, line...
    local dir="$1"; shift
    mkdir -p "$dir/.cs/local"
    printf '%s\n' "$@" > "$dir/.cs/local/config"
}

# --- The loader ---------------------------------------------------------------

# A reader under set -euo pipefail goes on with the environment alone when the
# machine's file is missing, is a directory, or cannot be read: no exit, no
# word on either stream, every key at its default.
test_loader_reads_nothing_from_a_file_it_cannot_read() {
    local probe="$TEST_TMPDIR/probe.sh" out rc=0
    cat > "$probe" <<'EOF'
set -euo pipefail
. "$1"
cs_config_source CS_STATUSLINE_LAYOUT
printf '%s|%s|%s|%s\n' "${CS_STATUSLINE_LAYOUT-unset}" "$_CS_CFG_SOURCE" "$_CS_CONFIG_IGNORED" "$_CS_CONFIG_COUNT_M"
EOF
    out=$(bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|unset|default||0" "$rc|$out" "no file: exit 0, nothing filled, nothing said" || return 1
    out=$(env -u HOME -u XDG_CONFIG_HOME bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|unset|default||0" "$rc|$out" "no HOME and no XDG_CONFIG_HOME: no machine file, no exit" || return 1
    mkdir -p "$MCFG"
    out=$(bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|unset|default||0" "$rc|$out" "a directory at the path reads as no file" || return 1
    rmdir "$MCFG"
    machine_cfg 'CS_STATUSLINE_LAYOUT=band'
    out=$(bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|band|machine||1" "$rc|$out" "the readable file fills the key (sensitivity)" || return 1
    chmod 000 "$MCFG"
    if [ -r "$MCFG" ]; then
        SKIP_REASON="a mode-000 file is readable here (running as root)"
        return 77
    fi
    out=$(bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|unset|default||0" "$rc|$out" "an unreadable file reads as no file" || return 1
    out=$(cs_plain -config get CS_STATUSLINE_LAYOUT) || rc=$?
    assert_eq "0|" "$rc|$out" "cs itself starts, and get prints the empty default" || return 1
}

# --- The verb --------------------------------------------------------------------

# A first set makes ~/.config/cs and writes the one line, and says where it
# went and when a change takes hold.
test_set_writes_a_new_machine_file() {
    local out rc=0
    out=$(cs_plain -config set CS_STATUSLINE_LAYOUT band) || rc=$?
    assert_eq "0|CS_STATUSLINE_LAYOUT=band in ~/.config/cs/config: applies at the next repaint" "$rc|$out" \
        "set says where the value went and when it applies" || return 1
    assert_eq "CS_STATUSLINE_LAYOUT=band" "$(cat "$MCFG")" "the file holds the one line" || return 1
    assert_eq "26" "$(wc -c < "$MCFG" | tr -d ' ')" "and ends in one newline" || return 1
}

# Every line a person typed stays, in order; the key's lines collapse into one,
# at the end; the same set again leaves the same bytes.
test_set_keeps_every_other_line() {
    machine_cfg '# my settings' 'CS_STATUSLINE_LAYOUT=capsules' '' 'CS_FOO=1' 'export CS_CLARIFY_DISABLE=1' \
        'CS_STATUSLINE_CTX_WARN=45' 'CS_STATUSLINE_LAYOUT=quiet'
    cs_plain -config set CS_STATUSLINE_LAYOUT band > /dev/null || { echo "  FAIL: set exited non-zero"; return 1; }
    assert_eq "# my settings

CS_FOO=1
export CS_CLARIFY_DISABLE=1
CS_STATUSLINE_CTX_WARN=45
CS_STATUSLINE_LAYOUT=band" "$(cat "$MCFG")" "other lines kept in order, the key once at the end" || return 1
    local before
    before=$(cat "$MCFG"; printf x)
    cs_plain -config set CS_STATUSLINE_LAYOUT band > /dev/null || { echo "  FAIL: the second set exited non-zero"; return 1; }
    assert_eq "$before" "$(cat "$MCFG"; printf x)" "the same set twice leaves the same bytes" || return 1
}

# A relative XDG_CONFIG_HOME counts as unset, as the XDG spec has it: set
# writes ~/.config/cs/config from any folder, and every reader run from
# another folder (the loader the hooks and the status line carry, and cs
# itself) reads that file.
test_machine_file_ignores_a_relative_xdg_config_home() {
    local probe="$TEST_TMPDIR/probe.sh" out rc=0
    mkdir -p "$TEST_TMPDIR/a" "$TEST_TMPDIR/b"
    (cd "$TEST_TMPDIR/a" && XDG_CONFIG_HOME=rel/cfg cs_plain -config set CS_STATUSLINE_LAYOUT band) > /dev/null \
        || { echo "  FAIL: set exited non-zero"; return 1; }
    assert_eq "CS_STATUSLINE_LAYOUT=band" "$(cat "$MCFG" 2>/dev/null)" "set writes ~/.config/cs/config" || return 1
    assert_eq "" "$(ls "$TEST_TMPDIR/a")" "set writes nothing under the folder it ran in" || return 1
    cat > "$probe" <<'EOF'
set -euo pipefail
. "$1"
cs_config_source CS_STATUSLINE_LAYOUT
printf '%s|%s\n' "${CS_STATUSLINE_LAYOUT-unset}" "$_CS_CFG_SOURCE"
EOF
    out=$(cd "$TEST_TMPDIR/b" && XDG_CONFIG_HOME=rel/cfg bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|band|machine" "$rc|$out" "the hooks' loader from another folder reads the file" || return 1
    out=$(cd "$TEST_TMPDIR/b" && XDG_CONFIG_HOME=rel/cfg cs_plain -config get CS_STATUSLINE_LAYOUT) || rc=$?
    assert_eq "0|band" "$rc|$out" "cs from another folder reads the file" || return 1
    out=$(cd "$TEST_TMPDIR/b" && env -u HOME XDG_CONFIG_HOME=rel/cfg bash "$probe" "$HOOKS/cs-config.sh" 2>&1) || rc=$?
    assert_eq "0|unset|default" "$rc|$out" "no HOME and a relative XDG_CONFIG_HOME name no machine file" || return 1
}

# unset removes every line of the key and keeps the rest; a key the file
# does not hold, or no file at all, changes nothing and is no error.
test_unset_removes_every_line_of_the_key() {
    local out rc=0
    out=$(cs_plain -config unset CS_STATUSLINE_LAYOUT) || rc=$?
    assert_eq "0|CS_STATUSLINE_LAYOUT is not in ~/.config/cs/config; nothing changed" "$rc|$out" "unset with no file" || return 1
    assert_not_exists "$MCFG" "unset makes no file" || return 1
    machine_cfg 'CS_STATUSLINE_LAYOUT=capsules' '# keep' 'CS_STATUSLINE_LAYOUT=band'
    out=$(cs_plain -config unset CS_STATUSLINE_LAYOUT) || rc=$?
    assert_eq "0|CS_STATUSLINE_LAYOUT removed from ~/.config/cs/config" "$rc|$out" "unset says what it removed" || return 1
    assert_eq "# keep" "$(cat "$MCFG")" "every line of the key went, the comment stayed" || return 1
    local before
    before=$(cat "$MCFG"; printf x)
    out=$(cs_plain -config unset CS_STATUSLINE_LAYOUT) || rc=$?
    assert_eq "0|CS_STATUSLINE_LAYOUT is not in ~/.config/cs/config; nothing changed" "$rc|$out" "unset of an absent key" || return 1
    assert_eq "$before" "$(cat "$MCFG"; printf x)" "and the bytes stay" || return 1
}

# A file unset cannot read is an error, not an absent key: a silent "nothing
# changed" would leave the key in force while saying it was never there.
test_unset_refuses_a_file_it_cannot_read() {
    if [ "$(id -u)" = 0 ]; then
        echo "  SKIP: root reads a mode-000 file"
        return 77
    fi
    local out rc=0
    machine_cfg 'CS_STATUSLINE_LAYOUT=capsules'
    chmod 000 "$MCFG"
    out=$(cs_plain -config unset CS_STATUSLINE_LAYOUT 2>&1) || rc=$?
    chmod 644 "$MCFG"
    assert_eq "1|Error: ~/.config/cs/config could not be read; nothing changed" "$rc|$out" "an unreadable file is an error" || return 1
    assert_eq "CS_STATUSLINE_LAYOUT=capsules" "$(cat "$MCFG")" "and the line stays" || return 1
}

# The setting of <key> as the porcelain reports it: "<value>|<source>".
_porcelain_value() {  # key, [session name]
    "$CS_BIN" ${2:+"$2"} -config list --porcelain | awk -F'\t' -v k="$1" '$1 == k { print $9 "|" $10 }'
}

# reset removes every line unset would remove for some setting, a value no
# reader takes included, and keeps every other line byte for byte; it counts
# settings, not lines, and readers fall back to the defaults. Nothing left to
# remove, or no file, changes nothing, makes nothing and needs no --yes.
test_reset_removes_every_setting_line_and_keeps_the_rest() {
    local out rc=0
    machine_cfg '# my settings' 'CS_STATUSLINE_LAYOUT=capsules' '' 'CS_FOO=1' 'export CS_CLARIFY_DISABLE=1' \
        ' CS_STATUSLINE_CTX_WARN=45' 'CS_STATUSLINE_CTX_WARN=45' 'CS_SECRETS_PASSWORD=x' 'CS_STATUSLINE_LAYOUT=bands' \
        'not a setting' 'CS_CLARIFY_DISABLE=1'
    assert_eq "capsules|machine" "$(_porcelain_value CS_STATUSLINE_LAYOUT)" "before the reset the file's value applies" || return 1
    out=$(cs_plain -config reset --yes) || rc=$?
    assert_eq "0|3 settings removed from ~/.config/cs/config" "$rc|$out" "reset counts the settings it removed" || return 1
    assert_eq "# my settings

CS_FOO=1
export CS_CLARIFY_DISABLE=1
 CS_STATUSLINE_CTX_WARN=45
CS_SECRETS_PASSWORD=x
not a setting
x" "$(cat "$MCFG"; printf x)" "every line of a setting went, every other line stayed as typed" || return 1
    assert_eq "-|default" "$(_porcelain_value CS_STATUSLINE_LAYOUT)" "readers see the default again" || return 1
    assert_eq "-|default" "$(_porcelain_value CS_CLARIFY_DISABLE)" "a flag too" || return 1
    local before
    before=$(cat "$MCFG"; printf x)
    rc=0
    out=$(cs_plain -config reset < /dev/null) || rc=$?
    assert_eq "0|nothing to reset in ~/.config/cs/config" "$rc|$out" "a file with no setting left, no --yes, no terminal" || return 1
    assert_eq "$before" "$(cat "$MCFG"; printf x)" "and the bytes stay" || return 1
    rm -rf "$HOME/.config"
    out=$(cs_plain -config reset < /dev/null) || rc=$?
    assert_eq "0|no settings file at ~/.config/cs/config; nothing to reset" "$rc|$out" "no file" || return 1
    assert_not_exists "$HOME/.config" "reset makes no directory" || return 1
}

# Without --yes reset asks on a terminal and changes the file only on y or Y;
# without a terminal it refuses with status 2. --yes or -y, before or after
# reset, asks nothing.
test_reset_asks_on_a_terminal_and_refuses_without_one() {
    local out rc=0 before
    machine_cfg 'CS_CLARIFY_DISABLE=1' '# keep' 'CS_STATUSLINE_LAYOUT=band'
    before=$(cat "$MCFG"; printf x)
    out=$(cs_plain -config reset < /dev/null) || rc=$?
    assert_eq "2|Error: cs -config reset needs --yes without a terminal" "$rc|$out" "no terminal and no --yes" || return 1
    assert_eq "$before" "$(cat "$MCFG"; printf x)" "the refusal wrote nothing" || return 1
    local answer
    for answer in n N yes ''; do
        rc=0
        out=$(printf '%s\n' "$answer" | CS_ASSUME_TTY=1 cs_plain -config reset) || rc=$?
        assert_eq "0|Remove 2 settings from ~/.config/cs/config? [y/N] nothing changed" "$rc|$out" "the answer '$answer' declines" || return 1
        assert_eq "$before" "$(cat "$MCFG"; printf x)" "and '$answer' wrote nothing" || return 1
    done
    rc=0
    out=$(CS_ASSUME_TTY=1 cs_plain -config reset < /dev/null) || rc=$?
    assert_eq "0|Remove 2 settings from ~/.config/cs/config? [y/N] nothing changed" "$rc|$out" "no answer at all declines" || return 1
    rc=0
    out=$(printf 'Y\n' | CS_ASSUME_TTY=1 cs_plain -config reset) || rc=$?
    assert_eq "0|Remove 2 settings from ~/.config/cs/config? [y/N] 2 settings removed from ~/.config/cs/config" "$rc|$out" "Y removes" || return 1
    assert_eq "# keep" "$(cat "$MCFG")" "the comment stayed" || return 1
    machine_cfg 'CS_CLARIFY_DISABLE=1'
    out=$(printf 'y\n' | CS_ASSUME_TTY=1 cs_plain -config reset) || rc=$?
    assert_eq "0|Remove 1 setting from ~/.config/cs/config? [y/N] 1 setting removed from ~/.config/cs/config" "$rc|$out" "y removes, one setting" || return 1
    assert_eq "" "$(cat "$MCFG")" "the file is empty" || return 1
    local form
    for form in 'reset -y' '--yes reset' '-y reset'; do
        machine_cfg 'CS_CLARIFY_DISABLE=1'
        # shellcheck disable=SC2086  # the form is two words
        out=$(cs_plain -config $form < /dev/null) || rc=$?
        assert_eq "0|1 setting removed from ~/.config/cs/config" "$rc|$out" "cs -config $form asks nothing" || return 1
    done
    machine_cfg 'CS_CLARIFY_DISABLE=1'
    _refused "Usage: cs [<name>] -config list [--porcelain] | get <KEY> | set <KEY> <value> | unset <KEY> | reset [--yes]" \
        -config reset --force || return 1
    _refused "Usage: cs [<name>] -config list [--porcelain] | get <KEY> | set <KEY> <value> | unset <KEY> | reset [--yes]" \
        -config reset --yes CS_CLARIFY_DISABLE || return 1
    assert_eq "CS_CLARIFY_DISABLE=1" "$(cat "$MCFG")" "a refused form wrote nothing" || return 1
}

# A key the environment also sets keeps the environment's value after a reset,
# and reset says so on stderr, as set does.
test_reset_names_a_key_the_environment_still_sets() {
    local rc=0
    machine_cfg 'CS_STATUSLINE_LAYOUT=capsules' 'CS_CLARIFY_DISABLE=1'
    CS_STATUSLINE_LAYOUT=band "$CS_BIN" -config reset --yes > "$TEST_TMPDIR/out" 2> "$TEST_TMPDIR/err" || rc=$?
    assert_eq "0|2 settings removed from ~/.config/cs/config" "$rc|$(cat "$TEST_TMPDIR/out")" "stdout is the count" || return 1
    assert_eq "CS_STATUSLINE_LAYOUT is also set in your environment (band), which wins until you unset it there" \
        "$(cat "$TEST_TMPDIR/err")" "stderr names the key the environment pins" || return 1
}

# The named form empties the session's own file of settings and leaves this
# machine's alone, whose values readers in that session see again; the
# session's vet runs before anything is asked or written.
test_named_reset_touches_only_the_session_file() {
    local dir out rc=0
    dir=$(create_test_session_with_git alpha)
    machine_cfg 'CS_STATUSLINE_LAYOUT=band'
    session_cfg "$dir" 'CS_STATUSLINE_LAYOUT=capsules' '# mine' 'CS_CLARIFY_DISABLE=1'
    assert_eq "capsules|session" "$(_porcelain_value CS_STATUSLINE_LAYOUT alpha)" "before the reset the session's value applies" || return 1
    out=$(cs_plain alpha -config reset --yes) || rc=$?
    assert_eq "0|2 settings removed from alpha/.cs/local/config" "$rc|$out" "the named reset says the session's file" || return 1
    assert_eq "# mine" "$(cat "$dir/.cs/local/config")" "the session's file keeps its comment" || return 1
    assert_eq "CS_STATUSLINE_LAYOUT=band" "$(cat "$MCFG")" "the machine's file is untouched" || return 1
    assert_eq "band|machine" "$(_porcelain_value CS_STATUSLINE_LAYOUT alpha)" "the session sees the machine's value" || return 1
    assert_eq "-|default" "$(_porcelain_value CS_CLARIFY_DISABLE alpha)" "and the default where the machine sets none" || return 1
    local beta
    beta=$(create_test_session beta)
    out=$(cs_plain beta -config reset < /dev/null) || rc=$?
    assert_eq "0|no settings file at beta/.cs/local/config; nothing to reset" "$rc|$out" "a session with no file" || return 1
    assert_not_exists "$beta/.cs/local/config" "reset makes no session file" || return 1
    _refused "No such session: nosuch" nosuch -config reset --yes || return 1
    session_cfg "$dir" 'CS_CLARIFY_DISABLE=1'
    printf 'x\n' > "$dir/.cs/local/state"
    (cd "$dir" && git add -f .cs/local/state && git commit -q -m "track local state")
    rc=0
    out=$(printf 'y\n' | CS_ASSUME_TTY=1 cs_plain alpha -config reset) || rc=$?
    assert_eq "1|Error: .cs/local/state is tracked in git (per-actor state must stay local). Fix with: git -C $dir --literal-pathspecs rm -r --cached -- .cs/local && git -C $dir commit -m 'stop tracking .cs/local'" \
        "$rc|$out" "a session whose .cs/local git tracks is refused before the question" || return 1
    assert_eq "CS_CLARIFY_DISABLE=1" "$(cat "$dir/.cs/local/config")" "and nothing is written" || return 1
}

# Each refusal names the key and what it takes, exits 1 and writes nothing.
_refused() {  # expected message, cs arguments...
    local want="$1" out rc=0
    shift
    out=$(cs_plain "$@") || rc=$?
    assert_eq "1|Error: $want" "$rc|$out" "cs $*" || return 1
}

test_set_refuses_what_no_reader_takes() {
    machine_cfg '# untouched'
    local before key reason
    before=$(cat "$MCFG")
    _refused "CS_FOO is not a cs setting; cs -config list names every one" -config set CS_FOO 1 || return 1
    while IFS='|' read -r key reason; do
        _refused "$key is not kept in cs's config: $reason. Export it in your shell." -config set "$key" x || return 1
    done <<'EOF2'
CS_SECRETS_PASSWORD|it is a secret, and the file is plain text
CLAUDE_CODE_BIN|it names a program cs runs, which a file a plugin can write must not choose
CS_TMUX_BIN|it names a program cs runs, which a file a plugin can write must not choose
CS_REWRITE_CMD|it names a program cs runs, which a file a plugin can write must not choose
CS_REAL_EDITOR|it names a program cs runs, which a file a plugin can write must not choose
CS_SESSIONS_ROOT|it names where every session lives, and each process keys on it
CS_SECRETS_BACKEND|it moves where cs-secrets looks, and every stored secret would vanish from view until it moved back
CS_PLATFORM_OVERRIDE|it moves where cs-secrets looks, and every stored secret would vanish from view until it moved back
CS_USAGE_DIR|it names a directory the status line writes to
CS_ACTOR|identity has its own per-session file, .cs/local/identity, which outranks a machine-wide name
EOF2
    _refused "CS_STATUSLINE_CAPS is not kept in cs's config: it has its own record, which cs -statusline caps on|off|ask writes. Export it in your shell." \
        -config set CS_STATUSLINE_CAPS 1 || return 1
    _refused "CS_STATUSLINE_LAYOUT is quiet, band or capsules; got bands" -config set CS_STATUSLINE_LAYOUT bands || return 1
    _refused "CS_STATUSLINE_SEGMENTS is a comma-separated list of logo, session, notes, mail, pane, git, model, ctx, limits, fable and cost, each at most once; got logo,logo" \
        -config set CS_STATUSLINE_SEGMENTS logo,logo || return 1
    _refused "CS_STATUSLINE_BAND is a palette name, brand, periwinkle, session, none or r;g;b; got magenta" -config set CS_STATUSLINE_BAND magenta || return 1
    _refused "CS_STATUSLINE_COLS is a column count from 1 to 9999; got 080" -config set CS_STATUSLINE_COLS 080 || return 1
    _refused "CS_STATUSLINE_CTX_WARN is a whole number of 1 to 3 digits; got 1000" -config set CS_STATUSLINE_CTX_WARN 1000 || return 1
    _refused "CS_SCOPE_BUDGET_MS is a whole number of milliseconds of 1 to 7 digits (0 skips the past-conversations search); got 12345678" \
        -config set CS_SCOPE_BUDGET_MS 12345678 || return 1
    _refused "CS_NARRATIVE_MAX_BYTES is a byte count above 0 of at most 15 digits; got 0" -config set CS_NARRATIVE_MAX_BYTES 0 || return 1
    _refused "CS_ROTATE_FORCE_CTX is off, 0 or a percentage from 1 to 100; got 101" -config set CS_ROTATE_FORCE_CTX 101 || return 1
    _refused "CS_REWRITE_PROVIDER is claude, claude-api, openai, openai-api, gemini, gemini-api, grok or xai; got grok-api" \
        -config set CS_REWRITE_PROVIDER grok-api || return 1
    _refused "CS_REWRITE_MODEL is a model name of letters, digits and . _ : / -, starting with a letter or digit, at most 128 characters; got -x" \
        -config set CS_REWRITE_MODEL -x || return 1
    _refused "CS_TERM_BG_RGB is r;g;b, each 0 to 255; got 1;2;256" -config set CS_TERM_BG_RGB '1;2;256' || return 1
    _refused "CS_CLARIFY_DISABLE is 1 (on) or 0 (off); got yes" -config set CS_CLARIFY_DISABLE yes || return 1
    _refused "CS_REWRITE_TIMEOUT is a whole number of seconds of 1 to 7 digits; got 2s" -config set CS_REWRITE_TIMEOUT 2s || return 1
    _refused "CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 7" -config set CS_IMAGE_COLUMNS 7 || return 1
    _refused "CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 181" -config set CS_IMAGE_COLUMNS 181 || return 1
    _refused "CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 0180" -config set CS_IMAGE_COLUMNS 0180 || return 1
    _refused "CS_IMAGE_COLUMNS is a whole number from 8 to 180; got 1e2" -config set CS_IMAGE_COLUMNS 1e2 || return 1
    _refused "CS_CLARIFY_DISABLE takes a value; cs -config unset CS_CLARIFY_DISABLE removes it" -config set CS_CLARIFY_DISABLE '' || return 1
    _refused "CS_STATUSLINE_BAND is a palette name, brand, periwinkle, session, none or r;g;b; got red?x" \
        -config set CS_STATUSLINE_BAND "red$(printf '\t')x" || return 1
    _refused "CS_STATUSLINE_BAND is a palette name, brand, periwinkle, session, none or r;g;b; got red?x" \
        -config set CS_STATUSLINE_BAND "red
x" || return 1
    _refused "Usage: cs [<name>] -config list [--porcelain] | get <KEY> | set <KEY> <value> | unset <KEY> | reset [--yes]" -config set CS_CLARIFY_DISABLE || return 1
    _refused "Usage: cs [<name>] -config list [--porcelain] | get <KEY> | set <KEY> <value> | unset <KEY> | reset [--yes]" -config || return 1
    _refused "CS_FOO is not a cs setting; cs -config list names every one" -config get CS_FOO || return 1
    _refused "CS_ACTOR is not kept in cs's config: identity has its own per-session file, .cs/local/identity, which outranks a machine-wide name. Export it in your shell." \
        -config unset CS_ACTOR || return 1
    assert_eq "$before" "$(cat "$MCFG")" "no refusal wrote the file" || return 1
}

# CS_IMAGE_COLUMNS takes the widths the images mod draws, 8 to 180 columns,
# with its ends included.
test_set_takes_image_columns_from_8_to_180() {
    local out rc value
    for value in 8 180 080; do
        rc=0
        out=$(cs_plain -config set CS_IMAGE_COLUMNS "$value") || rc=$?
        assert_eq "0|CS_IMAGE_COLUMNS=$value in ~/.config/cs/config: applies by your next prompt" "$rc|$out" "set CS_IMAGE_COLUMNS $value" || return 1
        assert_eq "CS_IMAGE_COLUMNS=$value" "$(cat "$MCFG")" "the machine's file holds $value" || return 1
    done
}

# CS_GROUP_PANES is all or none: whether opening a group opens a tmux window
# with a pane per member, from the next launch.
test_set_takes_group_panes_all_or_none() {
    local out rc value
    for value in all none; do
        rc=0
        out=$(cs_plain -config set CS_GROUP_PANES "$value") || rc=$?
        assert_eq "0|CS_GROUP_PANES=$value in ~/.config/cs/config: applies at the next launch" "$rc|$out" "set CS_GROUP_PANES $value" || return 1
        assert_eq "CS_GROUP_PANES=$value" "$(cat "$MCFG")" "the machine's file holds $value" || return 1
    done
    _refused "CS_GROUP_PANES is all or none; got some" -config set CS_GROUP_PANES some || return 1
    assert_eq "CS_GROUP_PANES=none" "$(cat "$MCFG")" "the refusal wrote nothing" || return 1
}

# The named form writes the session's own file, after the session's vet: a
# session whose .cs/local git tracks a file, or whose config is a link out,
# is refused before anything is written.
test_named_set_writes_the_session_file() {
    local dir out rc=0 outside="$TEST_TMPDIR/outside"
    dir=$(create_test_session_with_git alpha)
    out=$(cs_plain alpha -config set CS_CLARIFY_DISABLE 1) || rc=$?
    assert_eq "0|CS_CLARIFY_DISABLE=1 in alpha/.cs/local/config: applies at your next prompt" "$rc|$out" "the named set says the session's file" || return 1
    assert_eq "CS_CLARIFY_DISABLE=1" "$(cat "$dir/.cs/local/config")" "the session's file holds the line" || return 1
    assert_not_exists "$MCFG" "the machine's file is not written" || return 1
    _refused "No such session: nosuch" nosuch -config set CS_CLARIFY_DISABLE 1 || return 1
    rm "$dir/.cs/local/config"
    printf 'theirs\n' > "$outside"
    ln -s "$outside" "$dir/.cs/local/config"
    out=$(cs_plain alpha -config set CS_CLARIFY_DISABLE 1) || rc=$?
    assert_eq "1" "$rc" "a config linked out of the session is refused; output: $out" || return 1
    assert_eq "Error: .cs/local/config is a symlink to $outside, outside the session, and cs writes through it. Replace it with a real file or directory, or cs -rm the session." "$out" \
        "the vet names the link" || return 1
    assert_eq "theirs" "$(cat "$outside")" "the link's target is unchanged" || return 1
    rm "$dir/.cs/local/config"
    printf 'x\n' > "$dir/.cs/local/state"
    (cd "$dir" && git add -f .cs/local/state && git commit -q -m "track local state")
    rc=0
    out=$(cs_plain alpha -config set CS_CLARIFY_DISABLE 1) || rc=$?
    assert_eq "1" "$rc" "a session whose .cs/local git tracks is refused; output: $out" || return 1
    assert_eq "Error: .cs/local/state is tracked in git (per-actor state must stay local). Fix with: git -C $dir --literal-pathspecs rm -r --cached -- .cs/local && git -C $dir commit -m 'stop tracking .cs/local'" "$out" \
        "the refusal names the tracked file and the fix" || return 1
    assert_not_exists "$dir/.cs/local/config" "nothing is written" || return 1
}

# Precedence: the environment over the session's file over the machine's over
# nothing. A session's 0 turns a machine's 1 off for both reader shapes.
test_get_follows_the_precedence() {
    local dir
    dir=$(create_test_session alpha)
    machine_cfg 'CS_STATUSLINE_CTX_WARN=45' 'CS_NO_MAIL_WAKE=1'
    session_cfg "$dir" 'CS_STATUSLINE_CTX_WARN=50' 'CS_NO_MAIL_WAKE=0'
    assert_eq "55" "$(CS_STATUSLINE_CTX_WARN=55 cs_plain alpha -config get CS_STATUSLINE_CTX_WARN)" "the shell wins" || return 1
    assert_eq "50" "$(cs_plain alpha -config get CS_STATUSLINE_CTX_WARN)" "the session's file next" || return 1
    assert_eq "50" "$(CLAUDE_SESSION_DIR="$dir" cs_plain -config get CS_STATUSLINE_CTX_WARN)" \
        "inside the session the session's file counts" || return 1
    assert_eq "45" "$(cs_plain -config get CS_STATUSLINE_CTX_WARN)" "outside any session the machine's" || return 1
    assert_eq "" "$(cs_plain alpha -config get CS_NO_MAIL_WAKE)" "a session 0 reads as unset" || return 1
    assert_eq "1" "$(cs_plain -config get CS_NO_MAIL_WAKE)" "the machine's 1 stands outside it" || return 1
    rm "$MCFG"
    local out rc=0
    out=$(cs_plain -config get CS_STATUSLINE_CTX_WARN) || rc=$?
    assert_eq "0|" "$rc|$out" "nothing sets it: empty, exit 0" || return 1
}

# The key reaches bash's indirect expansion, which evaluates an array
# subscript: a key that is not a name is refused before any lookup runs it.
test_a_key_that_is_not_a_name_runs_nothing() {
    local out rc=0 verb
    for verb in get unset "set"; do
        rc=0
        if [ "$verb" = set ]; then
            out=$(cs_plain -config set 'x[$(echo INJECTED >&2)]' 1) || rc=$?
        else
            out=$(cs_plain -config "$verb" 'x[$(echo INJECTED >&2)]') || rc=$?
        fi
        assert_eq "1|Error: x[\$(echo INJECTED >&2)] is not a cs setting; cs -config list names every one" "$rc|$out" \
            "$verb refuses the key by name and runs nothing of it" || return 1
    done
}

# A named verb runs for the session it names: its settings file decides,
# not the caller's or the machine's alone. The budget line names the file's.
test_a_named_verb_reads_the_target_sessions_file() {
    local dir out rc=0 live
    dir=$(create_test_session_with_git alpha)
    out=$(cs_plain alpha -narrative rotate) || rc=$?
    [ "$rc" -eq 1 ] || { echo "  FAIL: expected the missing-narrative refusal, got $rc: $out"; return 1; }
    live=$(printf '%s\n' "$out" | sed -n 's/^Error: No narrative for actor [^ ]* at //p')
    [ -n "$live" ] || { echo "  FAIL: the refusal names no path: $out"; return 1; }
    mkdir -p "$(dirname "$live")"
    printf '## one\n\nnote\n' > "$live"
    session_cfg "$dir" 'CS_NARRATIVE_MAX_BYTES=204800'
    out=$(cs_plain alpha -narrative rotate) || { echo "  FAIL: rotate exited non-zero: $out"; return 1; }
    assert_eq "(budget 200 KB)" "$(printf '%s\n' "$out" | grep -o '(budget [0-9]* KB)')" "the session's own budget" || return 1
    rm "$dir/.cs/local/config"
    out=$(cs_plain alpha -narrative rotate) || { echo "  FAIL: rotate exited non-zero: $out"; return 1; }
    assert_eq "(budget 128 KB)" "$(printf '%s\n' "$out" | grep -o '(budget [0-9]* KB)')" "without the file the default (sensitivity)" || return 1
}

# A key no file keeps is skipped by name, its value never shown: the one
# such key that is a secret would otherwise reach the listing and doctor.
test_list_hides_the_value_of_a_key_no_file_keeps() {
    local out
    machine_cfg 'CS_SECRETS_PASSWORD=hunter2' 'CS_FOO=1'
    out=$(cs_plain -config list) || { echo "  FAIL: list exited non-zero: $out"; return 1; }
    case "$out" in *hunter2*) echo "  FAIL: the listing shows the secret"; return 1 ;; esac
    assert_eq "  line 1: CS_SECRETS_PASSWORD=(hidden): not kept in cs's config
  line 2: CS_FOO=1: not a cs setting" "$(printf '%s\n' "$out" | sed -n '/^Ignored in /,$p' | sed 1d)" "the key is named, the value is not" || return 1
    out=$(cs_plain -doctor 2>&1) || true
    case "$out" in *hunter2*) echo "  FAIL: doctor shows the secret"; return 1 ;; esac
}

# The porcelain is the one record the panel and the cs mod parse: one line per
# allowed key, table order, twelve tab-separated fields, nothing else.
_porcelain_world() {
    local dir
    dir=$(create_test_session alpha)
    machine_cfg '# machine settings' 'CS_STATUSLINE_LAYOUT=band' 'CS_STATUSLINE_CTX_WARN=45' \
        'CS_STATUSLINE_BAND=magenta' 'CS_NO_MAIL_WAKE=1' 'CS_FOO=1'
    session_cfg "$dir" 'CS_STATUSLINE_CTX_WARN=50' 'CS_NO_MAIL_WAKE=0' 'CS_CLARIFY_DISABLE=1' 'CS_ROTATE_FORCE_CTX=101'
}

test_list_porcelain_equals_the_golden_record() {
    _porcelain_world
    local out rc=0
    out=$(CS_STATUSLINE_FRAME=6 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 "$CS_BIN" alpha -config list --porcelain 2>"$TEST_TMPDIR/err") || rc=$?
    assert_eq "0" "$rc" "list --porcelain exits 0" || return 1
    assert_eq "" "$(cat "$TEST_TMPDIR/err")" "and says nothing on stderr" || return 1
    assert_eq "$(cat "$SCRIPT_DIR/fixtures/config-porcelain.txt")" "$out" "stdout is the golden record" || return 1
    assert_eq "52" "$(printf '%s\n' "$out" | awk -F'\t' 'NF == 12' | wc -l | tr -d ' ')" "52 records of 12 fields" || return 1
}

# A key that turns something off (*_NO_*, *_DISABLE) has an inverted edit
# kind, flagoff, or shelloff where the pane takes no change, and a label that
# names the feature, so the pane shows the feature on while the key is off.
# Every record's last field says what the setting does, short enough for the
# pane's footer.
test_porcelain_names_features_and_describes_each() {
    local out rc=0
    out=$("$CS_BIN" -config list --porcelain 2>&1) || rc=$?
    assert_eq "0" "$rc" "list --porcelain exits 0: $out" || return 1
    assert_eq "" "$(printf '%s\n' "$out" | awk -F'\t' '$4 !~ /^(flag|flagoff|choice|text|shell|shelloff)$/ { print $1 ": " $4 }')" \
        "every edit kind is one of the six" || return 1
    assert_eq "" "$(printf '%s\n' "$out" | awk -F'\t' '
        { off = ($1 ~ /_NO_|_DISABLE$/); inverted = ($4 == "flagoff" || $4 == "shelloff") }
        off != inverted { print $1 ": " $4 }')" "every key that turns something off, and no other, has an inverted kind" || return 1
    assert_eq "" "$(printf '%s\n' "$out" | awk -F'\t' '($4 == "flagoff" || $4 == "shelloff") && $3 ~ /^(No|Hide) / { print $1 ": " $3 }')" \
        "an inverted key's label names the feature" || return 1
    assert_eq "" "$(printf '%s\n' "$out" | awk -F'\t' '$12 == "" || $12 == "-" || length($12) > 110 { print $1 ": " length($12) }')" \
        "every record describes its setting in 1 to 110 characters" || return 1
}

# The human listing: every group, every key with its value, source and when,
# the note where the shell hides a file value, and the skipped lines.
test_list_prints_the_table_and_the_skipped_lines() {
    _porcelain_world
    local out
    out=$(CS_STATUSLINE_CTX_WARN=60 cs_plain alpha -config list) || { echo "  FAIL: list exited non-zero: $out"; return 1; }
    assert_eq "Status line" "$(printf '%s\n' "$out" | sed -n 1p)" "the first group heading" || return 1
    assert_eq "  CS_STATUSLINE_LAYOUT            band          machine  now" \
        "$(printf '%s\n' "$out" | grep '^  CS_STATUSLINE_LAYOUT ')" "a machine row" || return 1
    assert_eq "  CS_STATUSLINE_CTX_WARN          60            shell    now        (alpha/.cs/local/config has 50; your environment wins)" \
        "$(printf '%s\n' "$out" | grep '^  CS_STATUSLINE_CTX_WARN ')" "a shell row hiding a session value" || return 1
    assert_eq "  CS_CLARIFY_DISABLE              1             session  now" \
        "$(printf '%s\n' "$out" | grep '^  CS_CLARIFY_DISABLE ')" "a session row" || return 1
    assert_eq "  CS_STATUSLINE_BAND              session       default  now" \
        "$(printf '%s\n' "$out" | grep '^  CS_STATUSLINE_BAND ')" "a default row shows the default" || return 1
    assert_eq "Ignored in ~/.config/cs/config
  line 4: CS_STATUSLINE_BAND=magenta: not a palette name, brand, periwinkle, session, none or r;g;b
  line 6: CS_FOO=1: not a cs setting
Ignored in alpha/.cs/local/config
  line 4: CS_ROTATE_FORCE_CTX=101: not off, 0 or a percentage from 1 to 100" \
        "$(printf '%s\n' "$out" | sed -n '/^Ignored in /,$p')" "the skipped lines, file by file, at the end" || return 1
    assert_eq "Status line|Prompts|Rotation|Prompt bars|Rewriter (ctrl+g)|Terminal|Mail|Launch|Queue|Narrative|Ignored in ~/.config/cs/config|Ignored in alpha/.cs/local/config" \
        "$(printf '%s\n' "$out" | grep '^[A-Z]' | paste -sd '|' -)" "the ten groups in table order, each once, then the two files' skips" || return 1
    local rc=0
    out=$(cs_plain -config list) || rc=$?
    assert_eq "0|Status line|Prompts|Rotation|Prompt bars|Rewriter (ctrl+g)|Terminal|Mail|Launch|Queue|Narrative|Ignored in ~/.config/cs/config" \
        "$rc|$(printf '%s\n' "$out" | grep '^[A-Z]' | paste -sd '|' -)" "outside any session: the machine's file alone" || return 1
}

# Two sets of different keys started together both land: the writer takes the
# file's lock.
test_concurrent_sets_both_land() {
    "$CS_BIN" -config set CS_STATUSLINE_LAYOUT band > /dev/null 2>&1 &
    local a=$!
    "$CS_BIN" -config set CS_CLARIFY_DISABLE 1 > /dev/null 2>&1 &
    local b=$!
    wait "$a" || { echo "  FAIL: the first set failed"; return 1; }
    wait "$b" || { echo "  FAIL: the second set failed"; return 1; }
    assert_eq "CS_CLARIFY_DISABLE=1
CS_STATUSLINE_LAYOUT=band" "$(LC_ALL=C sort "$MCFG")" "both lines landed" || return 1
}

# The verb and the loader under macOS's bash 3.2, which cs supports: /bin
# first on PATH, so cs's env bash is that one.
test_verb_runs_under_bash_32() {
    case "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}' 2>/dev/null)" in
        3) ;;
        *) SKIP_REASON="no bash 3 at /bin/bash"; return 77 ;;
    esac
    _porcelain_world
    local out rc=0
    out=$(PATH="/bin:$PATH" CS_STATUSLINE_FRAME=6 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 \
        "$CS_BIN" alpha -config list --porcelain 2>&1) || rc=$?
    assert_eq "0" "$rc" "list --porcelain exits 0 under bash 3.2: $out" || return 1
    assert_eq "$(cat "$SCRIPT_DIR/fixtures/config-porcelain.txt")" "$out" "the same record under bash 3.2" || return 1
    out=$(PATH="/bin:$PATH" cs_plain alpha -config set CS_STATUSLINE_LAYOUT capsules) || rc=$?
    assert_eq "0|CS_STATUSLINE_LAYOUT=capsules in alpha/.cs/local/config: applies at the next repaint" "$rc|$out" "set under bash 3.2" || return 1
    assert_eq "capsules" "$(PATH="/bin:$PATH" cs_plain alpha -config get CS_STATUSLINE_LAYOUT)" "get under bash 3.2" || return 1
    out=$(PATH="/bin:$PATH" cs_plain alpha -config reset --yes) || rc=$?
    assert_eq "0|5 settings removed from alpha/.cs/local/config" "$rc|$out" "reset under bash 3.2" || return 1
    assert_eq "band" "$(PATH="/bin:$PATH" cs_plain alpha -config get CS_STATUSLINE_LAYOUT)" "the machine's value after the reset under bash 3.2" || return 1
}

# --- Readers ---------------------------------------------------------------------

SL_JSON='{"session_name":"s","workspace":{"current_dir":"/none"},"model":{"display_name":"Opus"},"context_window":{"used_percentage":10}}'

# One status line repaint in a bare environment: the test's HOME (where the
# machine's file lives) and the given VAR=value pairs, nothing inherited.
sl_run() {  # VAR=value...
    printf '%s' "$SL_JSON" | env -i PATH="$PATH" HOME="$HOME" TERM=xterm-256color COLORTERM=truecolor \
        CS_SESSIONS_ROOT="$CS_SESSIONS_ROOT" CS_STATUSLINE_NOW=1000 "$@" "$SL"
}

# A theme in a file is a pin over the launch's measurement: the bar draws as a
# shell pin of that theme would, and the measured background of the other
# theme no longer tints it.
test_a_file_theme_wins_over_the_launch_measurement() {
    local filed light dark
    machine_cfg 'CS_TERM_THEME=light'
    filed=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 'CS_TERM_BG_RGB=30;30;30')
    rm "$MCFG"
    light=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=light)
    dark=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 'CS_TERM_BG_RGB=30;30;30')
    [ -n "$light" ] || { echo "  FAIL: the light render is empty"; return 1; }
    [ "$dark" != "$light" ] || { echo "  FAIL: the dark measurement draws as light; nothing here would tell them apart"; return 1; }
    assert_eq "$light" "$filed" "the file's light draws as a light pin, untinted by 30;30;30" || return 1
}

# A measurement the loader did not fill stays: a file that sets other keys
# leaves the launch's light theme as it found it.
test_the_launch_measurement_stands_without_a_file_theme() {
    local kept dark light
    machine_cfg 'CS_STATUSLINE_CTX_WARN=40'
    kept=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=light CS_TERM_THEME_AUTO=1)
    light=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=light)
    dark=$(sl_run CS_STATUSLINE_LAYOUT=capsules CS_TERM_THEME=dark)
    [ "$dark" != "$light" ] || { echo "  FAIL: light and dark draw alike; nothing here would tell them apart"; return 1; }
    assert_eq "$light" "$kept" "the measured light still draws light" || return 1
}

# A background set before a launch that measured the theme is the user's,
# which CS_TERM_BG_RGB_PINNED says, and a file's background leaves it; an
# unmarked one beside the measured theme is the launch's, and a file's
# replaces it.
test_a_pinned_background_beside_a_measured_theme_is_the_shells() {
    assert_eq "30;30;30|shell" "$(CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' CS_TERM_BG_RGB_PINNED=1 \
        _porcelain_value CS_TERM_BG_RGB)" "a pinned background beside a measured theme is the shell's" || return 1
    assert_eq "30;30;30|launch" "$(CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' \
        _porcelain_value CS_TERM_BG_RGB)" "an unmarked one is the launch's" || return 1
    assert_eq "30;30;30|shell" "$(CS_TERM_BG_RGB='30;30;30' _porcelain_value CS_TERM_BG_RGB)" \
        "one with no measured theme is the shell's" || return 1
    machine_cfg 'CS_TERM_BG_RGB=1;2;3'
    assert_eq "30;30;30|shell" "$(CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' CS_TERM_BG_RGB_PINNED=1 \
        _porcelain_value CS_TERM_BG_RGB)" "a file's background leaves the pinned one" || return 1
    assert_eq "1;2;3|machine" "$(CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' \
        _porcelain_value CS_TERM_BG_RGB)" "and replaces the measured one" || return 1
}

# An edit reaches the next repaint: the same bar, its file rewritten between
# two renders, draws the second layout the second time.
test_the_status_line_follows_a_file_edit() {
    local first second band
    machine_cfg 'CS_STATUSLINE_LAYOUT=quiet'
    first=$(sl_run CS_TERM_THEME=light)
    machine_cfg 'CS_STATUSLINE_LAYOUT=band'
    second=$(sl_run CS_TERM_THEME=light)
    rm "$MCFG"
    band=$(sl_run CS_TERM_THEME=light CS_STATUSLINE_LAYOUT=band)
    [ "$first" != "$band" ] || { echo "  FAIL: quiet and band draw alike; nothing here would tell them apart"; return 1; }
    assert_eq "$band" "$second" "the repaint after the edit draws the band" || return 1
}

_scope_prompt() {  # session_dir
    CLAUDE_SESSION_DIR="$1" CLAUDE_SESSION_NAME="${1##*/}" CLAUDE_SESSION_META_DIR="$1/.cs" CS_SCOPE_BUDGET_MS=600000 \
        bash "$HOOKS/scope-prompt.sh" <<< '{"prompt":"look at the readme","hook_event_name":"UserPromptSubmit","session_id":"sid-test"}'
}

# scope-prompt.sh reads CS_SCOPE_TRACE_DISABLE for its launch mark before it
# loads any library, so it loads the settings first: a session file's 1
# leaves no trace at all.
test_scope_prompt_sees_a_session_file_before_its_launch_mark() {
    local dir
    dir=$(create_test_session_with_git alpha)
    session_cfg "$dir" 'CS_SCOPE_TRACE_DISABLE=1'
    _scope_prompt "$dir" > /dev/null 2>&1
    assert_not_exists "$dir/.cs/local/scope-prompt.trace" "the session's file turned the trace off" || return 1
    rm "$dir/.cs/local/config"
    _scope_prompt "$dir" > /dev/null 2>&1
    assert_file_exists "$dir/.cs/local/scope-prompt.trace" "without it the hook traces (sensitivity)" || return 1
}

# The ctrl+g shim and its child read the provider from the session's file: the
# shim hands the buffer to the vendor rewriter, and the vendor rewriter names
# the engine the file chose.
test_the_rewriter_and_its_child_read_the_file() {
    local dir hooks="$TEST_TMPDIR/hooks" f rc=0 out
    dir=$(create_test_session alpha)
    mkdir -p "$hooks"
    cp "$HOOKS/prompt-rewriter.sh" "$HOOKS/cs-config.sh" "$HOOKS/cs-shared.sh" "$hooks/"
    for f in vendor model; do
        printf '#!/bin/bash\nprintf "%%s %%s\\n" %s "$*" >> "%s"\n[ "${1:-}" = --label ] && exit 0\nprintf "%s: %%s" "$(cat)"\n' \
            "$f" "$TEST_TMPDIR/rewriters.log" "$f" > "$hooks/prompt-rewriter-$f.sh"
        chmod +x "$hooks/prompt-rewriter-$f.sh"
    done
    session_cfg "$dir" 'CS_REWRITE_PROVIDER=openai-api'
    f="$TEST_TMPDIR/claude-prompt-11111111-2222-3333-4444-555555555555.md"
    printf 'make it better' > "$f"
    CLAUDE_SESSION_DIR="$dir" bash "$hooks/prompt-rewriter.sh" "$f" < /dev/null > /dev/null 2>&1 || rc=$?
    assert_eq "0|vendor: make it better" "$rc|$(cat "$f")" "the shim took the vendor rewriter the file named" || return 1
    assert_eq "vendor --label
vendor " "$(cat "$TEST_TMPDIR/rewriters.log")" "and only the vendor rewriter ran" || return 1
    rm "$dir/.cs/local/config"
    printf 'make it better' > "$f"
    CLAUDE_SESSION_DIR="$dir" bash "$hooks/prompt-rewriter.sh" "$f" < /dev/null > /dev/null 2>&1
    assert_eq "model: make it better" "$(cat "$f")" "without the file the default rewriter runs (sensitivity)" || return 1
    session_cfg "$dir" 'CS_REWRITE_PROVIDER=gemini-api'
    out=$(CLAUDE_SESSION_DIR="$dir" GEMINI_API_KEY=not-a-real-key PATH=/usr/bin:/bin bash "$HOOKS/prompt-rewriter-vendor.sh" --label) || rc=$?
    assert_eq "0|api · gemini-flash-lite-latest" "$rc|$out" "the vendor child names the engine the file chose" || return 1
    rm "$dir/.cs/local/config"
    rc=0
    out=$(CLAUDE_SESSION_DIR="$dir" GEMINI_API_KEY=not-a-real-key PATH=/usr/bin:/bin bash "$HOOKS/prompt-rewriter-vendor.sh" --label) || rc=$?
    assert_eq "1|" "$rc|$out" "without the file it names none (sensitivity)" || return 1
}

# The launch reads the target session's file for its own decisions, and
# hands claude none of the file's values: claude's children read the files
# themselves, and a value claude inherited would pin the key over every later
# edit. The terminal is measured dark; the session's file says light.
test_the_launch_hands_claude_no_file_value() {
    local dir stub="$TEST_TMPDIR/claude-stub" got="$TEST_TMPDIR/claude-env" k
    dir=$(create_test_session_with_git alpha)
    {
        echo '#!/usr/bin/env bash'
        echo '{'
        for k in CS_NO_TASK_TOOLS CS_STATUSLINE_LAYOUT CS_TERM_THEME CS_TERM_THEME_AUTO CS_TERM_BG_RGB CLAUDE_CODE_ENABLE_TODO_TOOLS; do
            printf "    printf '%s=%%s\\\\n' \"\${%s-<unset>}\"\n" "$k" "$k"
        done
        printf "    printf 'bg source=%%s\\\\n' \"\$('%s' -config list --porcelain | awk -F'\\\\t' '\$1 == \"CS_TERM_BG_RGB\" { print \$10 }')\"\n" "$CS_BIN"
        printf '} > "%s"\n' "$got"
    } > "$stub"
    chmod +x "$stub"
    machine_cfg 'CS_STATUSLINE_LAYOUT=band'
    session_cfg "$dir" 'CS_NO_TASK_TOOLS=1' 'CS_TERM_THEME=light'
    CLAUDE_CODE_BIN="$stub" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' \
        "$CS_BIN" alpha <<< "" > "$TEST_TMPDIR/launch.out" 2>&1 || { echo "  FAIL: the launch failed"; cat "$TEST_TMPDIR/launch.out"; return 1; }
    assert_eq "CS_NO_TASK_TOOLS=<unset>
CS_STATUSLINE_LAYOUT=<unset>
CS_TERM_THEME=<unset>
CS_TERM_THEME_AUTO=<unset>
CS_TERM_BG_RGB=<unset>
CLAUDE_CODE_ENABLE_TODO_TOOLS=<unset>
bg source=default" "$(cat "$got")" "the file decided the launch, and claude inherits none of it" || return 1
    # The file's theme is the measured one: the measurement stands as one, so
    # claude's children read the background as the launch's, not as a pin
    # nobody exported.
    session_cfg "$dir" 'CS_TERM_THEME=dark'
    CLAUDE_CODE_BIN="$stub" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' \
        "$CS_BIN" alpha <<< "" > "$TEST_TMPDIR/launch.out" 2>&1 || { echo "  FAIL: the same-theme launch failed"; cat "$TEST_TMPDIR/launch.out"; return 1; }
    assert_eq "CS_NO_TASK_TOOLS=<unset>
CS_STATUSLINE_LAYOUT=<unset>
CS_TERM_THEME=dark
CS_TERM_THEME_AUTO=1
CS_TERM_BG_RGB=30;30;30
CLAUDE_CODE_ENABLE_TODO_TOOLS=1
bg source=launch" "$(cat "$got")" "a file theme equal to the measured one keeps the measurement a measurement" || return 1
    # The machine's light theme made cs's first load (outside the session)
    # drop the marker and the measured background; the session's dark theme,
    # the measured one, puts the marker back for claude.
    machine_cfg 'CS_TERM_THEME=light'
    CLAUDE_CODE_BIN="$stub" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 CS_TERM_BG_RGB='30;30;30' \
        "$CS_BIN" alpha <<< "" > "$TEST_TMPDIR/launch.out" 2>&1 || { echo "  FAIL: the two-file launch failed"; cat "$TEST_TMPDIR/launch.out"; return 1; }
    assert_eq "CS_NO_TASK_TOOLS=<unset>
CS_STATUSLINE_LAYOUT=<unset>
CS_TERM_THEME=dark
CS_TERM_THEME_AUTO=1
CS_TERM_BG_RGB=<unset>
CLAUDE_CODE_ENABLE_TODO_TOOLS=1
bg source=default" "$(cat "$got")" "a session theme equal to the measurement restores the marker a machine theme dropped" || return 1
    rm "$dir/.cs/local/config" "$MCFG"
    CLAUDE_CODE_BIN="$stub" CS_NO_UPDATE_CHECK=1 CS_NO_ITERM2=1 CS_TERM_THEME=dark CS_TERM_THEME_AUTO=1 \
        "$CS_BIN" alpha <<< "" > "$TEST_TMPDIR/launch.out" 2>&1 || { echo "  FAIL: the second launch failed"; cat "$TEST_TMPDIR/launch.out"; return 1; }
    assert_eq "CS_NO_TASK_TOOLS=<unset>
CS_STATUSLINE_LAYOUT=<unset>
CS_TERM_THEME=dark
CS_TERM_THEME_AUTO=1
CS_TERM_BG_RGB=<unset>
CLAUDE_CODE_ENABLE_TODO_TOOLS=1
bg source=default" "$(cat "$got")" "without the files the measurement and the opt-in go through (sensitivity)" || return 1
}

# The picker is a child of cs, and a theme the loader filled is unexported:
# run_tui hands the picker the theme cs resolved, a file's included.
test_the_picker_gets_the_theme_from_a_file() {
    local fake="$TEST_TMPDIR/fake-tui" out rc=0
    mkdir -p "$fake"
    printf '#!/bin/sh\nprintf "%%s\\n" "${CS_TERM_THEME-<unset>}" > "%s"\n' "$TEST_TMPDIR/tui-theme" > "$fake/cs-tui"
    chmod +x "$fake/cs-tui"
    machine_cfg 'CS_TERM_THEME=light'
    out=$(PATH="$fake:$PATH" "$CS_BIN" -tui 2>&1 < /dev/null) || rc=$?
    assert_eq "0|" "$rc|$out" "the picker ran and chose nothing" || return 1
    assert_eq "light" "$(cat "$TEST_TMPDIR/tui-theme")" "the picker got the file's theme" || return 1
}

# Which scripts must load the settings is derived from the allow-list: every
# script under hooks/ and bin/ that reads an allowed ${CS_KEY loads them first,
# at its top level (sourcing cs-config.sh, cs-shared.sh or cs-statusline), or
# carries the status line's spliced block.
test_every_reader_loads_the_settings_before_its_first_read() {
    local keys f got read load bad=""
    keys=$(sed -n "/^_CS_CONFIG_SPEC=(/,/^)/s/^    '\(CS_[A-Z0-9_]*\)|.*/\1/p" "$REPO/lib/03-config.sh" | paste -sd'|' -)
    assert_eq "52" "$(printf '%s\n' "$keys" | awk -F'|' '{ print NF }')" "the allow-list's 52 keys" || return 1
    for f in "$REPO"/hooks/*.sh "$REPO"/bin/cs-statusline "$REPO"/bin/cs-subagent-statusline "$REPO"/bin/cs-secrets; do
        case "${f##*/}" in cs-config.sh|cs-shared.sh) continue ;; esac
        got=$(awk -v keys="$keys" '
            BEGIN { re = "\\$\\{(" keys ")[:}=+-]" }
            /^# >>> lib\/03-config\.sh/ && !load { load = NR }
            /^[^[:space:]#]/ && /(^|[;&| ] *)(\.|source) / && /cs-config\.sh|cs-shared\.sh|cs-statusline|\$_cs_config|\$_cs_shared/ && !load { load = NR }
            !/^[[:space:]]*#/ && $0 ~ re && !read { read = NR }
            END { print read + 0, load + 0 }' "$f")
        read=${got% *}
        load=${got#* }
        [ "$read" -gt 0 ] || continue
        if [ "$load" -eq 0 ] || [ "$load" -gt "$read" ]; then
            bad="$bad ${f##*/}:read=$read,load=$load"
        fi
    done
    assert_eq "" "$bad" "every reader loads the settings before its first read" || return 1
}

# --- Doctor and uninstall -----------------------------------------------------------

# Doctor reads the same loader: a skipped line is a warning naming the file,
# the line and why; a shell value that hides a file's is said; the count row
# names both files; an Authority row says where its switch comes from.
test_doctor_names_skipped_lines_and_hidden_values() {
    local dir out
    dir=$(create_test_session alpha)
    machine_cfg 'CS_STATUSLINE_BAND=magenta' 'CS_STATUSLINE_CTX_WARN=45' 'CS_NO_MAIL_WAKE=1'
    session_cfg "$dir" 'CS_OBJECTIVE_CAPTURE_DISABLE=1'
    out=$(CS_STATUSLINE_CTX_WARN=50 CLAUDE_SESSION_DIR="$dir" CLAUDE_SESSION_META_DIR="$dir/.cs" CLAUDE_SESSION_NAME=alpha \
        cs_plain -doctor) || true
    assert_eq "  [ OK ] config: 2 settings in ~/.config/cs/config, 1 in this session's
  [WARN] config: ~/.config/cs/config line 1: CS_STATUSLINE_BAND=magenta: not a palette name, brand, periwinkle, session, none or r;g;b (skipped)
  [INFO] config: CS_STATUSLINE_CTX_WARN=50 in your environment hides 45 in ~/.config/cs/config" \
        "$(printf '%s\n' "$out" | grep -E '^  \[[A-Z ]{4}\] config: ')" "the config rows" || return 1
    assert_eq "off objective scope-prompt off: CS_OBJECTIVE_CAPTURE_DISABLE=1 (this session's config)" \
        "$(printf '%s\n' "$out" | awk '$2 == "objective" {$1=$1; print}')" "the Authority row names the session's file" || return 1
    assert_eq "on clarify scope-prompt off: CS_CLARIFY_DISABLE=1" \
        "$(printf '%s\n' "$out" | awk '$2 == "clarify" {$1=$1; print}')" "a default row names no source" || return 1
    rm "$MCFG" "$dir/.cs/local/config"
    out=$(cs_plain -doctor) || true
    assert_eq "  [ OK ] config: no ~/.config/cs/config (cs -config set keeps one)" \
        "$(printf '%s\n' "$out" | grep -E '^  \[[A-Z ]{4}\] config: ')" "no file, outside a session" || return 1
}

# CS_SCOPE_DISABLE is not a cs setting: doctor says so where it is set. In a
# file it is a skipped line like any other key cs does not know; exported from
# a shell, no file holds it, so doctor names the environment.
test_doctor_names_a_stale_scope_disable_where_it_is_set() {
    local dir out
    dir=$(create_test_session alpha)
    session_cfg "$dir" 'CS_SCOPE_DISABLE=1'
    out=$(CLAUDE_SESSION_DIR="$dir" CLAUDE_SESSION_META_DIR="$dir/.cs" CLAUDE_SESSION_NAME=alpha cs_plain -doctor) || true
    assert_eq "  [ OK ] config: no ~/.config/cs/config (cs -config set keeps one), 0 in this session's
  [WARN] config: alpha/.cs/local/config line 1: CS_SCOPE_DISABLE=1: not a cs setting (skipped)" \
        "$(printf '%s\n' "$out" | grep -E '^  \[[A-Z ]{4}\] config: ')" "a file's line is skipped as not a cs setting" || return 1
    rm "$dir/.cs/local/config"
    out=$(CS_SCOPE_DISABLE=1 cs_plain -doctor) || true
    assert_eq "  [ OK ] config: no ~/.config/cs/config (cs -config set keeps one)
  [WARN] config: CS_SCOPE_DISABLE=1 in your environment is not a cs setting and does nothing; remove it where your shell sets it" \
        "$(printf '%s\n' "$out" | grep -E '^  \[[A-Z ]{4}\] config: ')" "the environment's value is named" || return 1
    out=$(cs_plain -doctor) || true
    assert_eq "  [ OK ] config: no ~/.config/cs/config (cs -config set keeps one)" \
        "$(printf '%s\n' "$out" | grep -E '^  \[[A-Z ]{4}\] config: ')" "unset, doctor says nothing of it" || return 1
}

# Uninstall keeps the settings file, as it keeps statusline-caps: a reinstall
# should find the person's settings.
test_uninstall_keeps_the_settings_file() {
    local stub="$TEST_TMPDIR/mount-stub" out rc=0 f
    mkdir -p "$HOME/.local/bin" "$HOME/.claude"
    for f in cs cs-secrets cs-statusline cs-subagent-statusline; do
        printf '#!/bin/sh\n' > "$HOME/.local/bin/$f"
        chmod +x "$HOME/.local/bin/$f"
    done
    machine_cfg 'CS_STATUSLINE_LAYOUT=band'
    _stub_mount_table "$stub" "/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled)" || return 1
    out=$(printf 'ynnn' | PATH="$stub:$PATH" cs_plain -uninstall) || rc=$?
    assert_eq "0" "$rc" "uninstall completes: $out" || return 1
    assert_not_exists "$HOME/.local/bin/cs" "cs is gone" || return 1
    assert_eq "CS_STATUSLINE_LAYOUT=band" "$(cat "$MCFG")" "the settings file is kept as it was" || return 1
    assert_eq "Kept ~/.config/cs/config (your cs settings; delete it to forget them)" \
        "$(printf '%s\n' "$out" | grep '^Kept ~/.config/cs/config')" "and uninstall says so" || return 1
}

# --- Deliveries -----------------------------------------------------------------

# build.sh delivers lib/03-config.sh into the status line between two marker
# lines: the block is the fragment without its ABOUTME header, a second build
# changes nothing, and the committed status line is what the build writes.
test_build_splices_the_fragment_into_the_status_line() {
    local repo="$TEST_TMPDIR/build" d first
    mkdir -p "$repo/bin"
    cp -R "$REPO/lib" "$repo/lib"
    cp "$REPO/build.sh" "$REPO/install.sh.in" "$repo/"
    for d in hooks commands skills mods completions; do
        cp -R "$REPO/$d" "$repo/$d"
    done
    cp -p "$REPO/bin/cs-secrets" "$REPO/bin/cs-statusline" "$REPO/bin/cs-subagent-statusline" "$repo/bin/"
    rm -f "$repo/hooks/cs-config.sh" "$repo/hooks/cs-shared.sh"
    (cd "$repo" && bash build.sh > /dev/null) || { echo "  FAIL: build.sh failed"; return 1; }
    first=$(cat "$repo/bin/cs-statusline")
    (cd "$repo" && bash build.sh > /dev/null) || { echo "  FAIL: the second build.sh failed"; return 1; }
    assert_eq "$first" "$(cat "$repo/bin/cs-statusline")" "a second build leaves the status line as the first wrote it" || return 1
    assert_eq "$(sed '/^# ABOUTME:/d' "$REPO/lib/03-config.sh" | sed '1{/^$/d;}')" \
        "$(awk '/^# >>> lib\/03-config.sh/{f=1;next} /^# <<< lib\/03-config.sh/{f=0} f' "$repo/bin/cs-statusline")" \
        "the block is lib/03-config.sh without its header" || return 1
    [ -x "$repo/bin/cs-statusline" ] || { echo "  FAIL: the spliced status line lost its exec bit"; return 1; }
    assert_eq "$(cat "$REPO/bin/cs-statusline")" "$first" "the committed status line is the build's (run ./build.sh)" || return 1
    assert_eq "$(cat "$REPO/hooks/cs-config.sh")" "$(cat "$repo/hooks/cs-config.sh")" \
        "the committed hooks/cs-config.sh is the build's" || return 1
    assert_eq "$(cat "$REPO/lib/02-shared.sh" "$REPO/lib/03-config.sh")" "$(sed '1,2d' "$repo/hooks/cs-shared.sh")" \
        "hooks/cs-shared.sh carries both shared fragments" || return 1
}

# A mod imports nothing outside its folder, so each mod that reads a cs setting
# carries lib/mod-config.ts as hooks/cs-config.ts, built by build.sh under one
# generated line: every mod that imports it has a copy, no other mod does, and
# each copy is the build's.
test_build_copies_the_mod_settings_reader_into_each_mod_that_imports_it() {
    local importers copies mod
    importers=$(cd "$REPO/mods" && grep -l "from './cs-config'" -- */hooks/*.ts */hooks/*.tsx | cut -d/ -f1 | sort -u)
    copies=$(cd "$REPO/mods" && printf '%s\n' */hooks/cs-config.ts | cut -d/ -f1 | sort)
    assert_eq "cs
cs-images" "$importers" "the mods that read a cs setting" || return 1
    assert_eq "$importers" "$copies" "each importing mod, and no other, carries hooks/cs-config.ts" || return 1
    for mod in $copies; do
        assert_eq "$(printf '%s\n' '// Generated by build.sh from lib/mod-config.ts. Edit that file, never this one.'; cat "$REPO/lib/mod-config.ts")" \
            "$(cat "$REPO/mods/$mod/hooks/cs-config.ts")" "mods/$mod/hooks/cs-config.ts is the build's (run ./build.sh)" || return 1
    done
}

# The status line, its subagent rows and the Stop hook decide the context
# thresholds on paths that run every repaint or every turn, so each keeps its
# default as a literal where cs -config, the panel and the launch's resume
# prompt read the record. A literal that drifts from the record applies one
# default while the panel names another.
test_render_path_context_defaults_are_the_records() {
    local porcelain spec key file literal want
    porcelain=$("$CS_BIN" -config list --porcelain) || { echo "  FAIL: cs -config list --porcelain failed"; return 1; }
    for spec in "CS_STATUSLINE_CTX_WARN bin/cs-statusline" "CS_STATUSLINE_CTX_CRIT bin/cs-statusline" \
        "CS_STATUSLINE_CTX_WARN bin/cs-subagent-statusline" "CS_STATUSLINE_CTX_CRIT bin/cs-subagent-statusline" \
        "CS_ROTATE_NUDGE_CTX hooks/stop-notices.sh" "CS_CTX_WARN_CTX hooks/stop-notices.sh"; do
        key=${spec%% *}
        file=${spec#* }
        literal=$(sed -n "s/.*_num_or \"\\\${$key:-}\" \\([0-9][0-9]*\\).*/\\1/p" "$REPO/$file")
        want=$(awk -F'\t' -v k="$key" '$1 == k { print $6 }' <<< "$porcelain")
        [ -n "$want" ] || { echo "  FAIL: the record names no default for $key"; return 1; }
        assert_eq "$want" "$literal" "$file reads $key with the record's default" || return 1
    done
}

echo ""
echo "cs -config tests"
echo "================"
echo ""

run_test test_loader_reads_nothing_from_a_file_it_cannot_read
run_test test_set_writes_a_new_machine_file
run_test test_machine_file_ignores_a_relative_xdg_config_home
run_test test_set_keeps_every_other_line
run_test test_unset_removes_every_line_of_the_key
run_test test_unset_refuses_a_file_it_cannot_read
run_test test_reset_removes_every_setting_line_and_keeps_the_rest
run_test test_reset_asks_on_a_terminal_and_refuses_without_one
run_test test_reset_names_a_key_the_environment_still_sets
run_test test_named_reset_touches_only_the_session_file
run_test test_set_refuses_what_no_reader_takes
run_test test_set_takes_image_columns_from_8_to_180
run_test test_set_takes_group_panes_all_or_none
run_test test_named_set_writes_the_session_file
run_test test_get_follows_the_precedence
run_test test_a_key_that_is_not_a_name_runs_nothing
run_test test_a_named_verb_reads_the_target_sessions_file
run_test test_list_hides_the_value_of_a_key_no_file_keeps
run_test test_list_porcelain_equals_the_golden_record
run_test test_porcelain_names_features_and_describes_each
run_test test_list_prints_the_table_and_the_skipped_lines
run_test test_concurrent_sets_both_land
run_test test_verb_runs_under_bash_32
run_test test_a_file_theme_wins_over_the_launch_measurement
run_test test_the_launch_measurement_stands_without_a_file_theme
run_test test_a_pinned_background_beside_a_measured_theme_is_the_shells
run_test test_the_status_line_follows_a_file_edit
run_test test_scope_prompt_sees_a_session_file_before_its_launch_mark
run_test test_the_rewriter_and_its_child_read_the_file
run_test test_the_launch_hands_claude_no_file_value
run_test test_the_picker_gets_the_theme_from_a_file
run_test test_every_reader_loads_the_settings_before_its_first_read
run_test test_doctor_names_skipped_lines_and_hidden_values
run_test test_doctor_names_a_stale_scope_disable_where_it_is_set
run_test test_uninstall_keeps_the_settings_file
run_test test_build_splices_the_fragment_into_the_status_line
run_test test_build_copies_the_mod_settings_reader_into_each_mod_that_imports_it
run_test test_render_path_context_defaults_are_the_records

report_results
