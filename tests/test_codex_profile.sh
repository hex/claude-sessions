#!/usr/bin/env bash
# ABOUTME: Pin the trusted commands and exercise byte-preserving profile edits.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
unset CODEX_HOME CS_AGENT
source "$SCRIPT_DIR/../lib/76-codex-profile.sh"

_profile_mode() {
    perl -e 'printf "%o", (stat shift)[2] & 07777' "$1"
}

test_codex_profile_commands() {
    local CODEX_HOME="$TEST_TMPDIR/home with spaces" CS_CLAUDE_DIR="/work/agent's dir"
    export CS_CLAUDE_DIR
    local file="$CODEX_HOME/cs.config.toml"
    mkdir -p "$CODEX_HOME"
    assert_eq "$file" "$(_codex_profile_file)" || return 1
    _codex_profile_ensure || return 1
    assert_file_exists "$file" "missing profile" || return 1
    # Codex asks for trust again when the command definition changes.
    cat > "$TEST_TMPDIR/expected" <<'BLOCK'
# cs wrote these Codex hooks
[[hooks.SessionStart]]
[[hooks.SessionStart.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' session-start"
timeout = 10

[[hooks.UserPromptSubmit]]
[[hooks.UserPromptSubmit.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' user-prompt"
timeout = 10

[[hooks.PreToolUse]]
matcher = "apply_patch"
[[hooks.PreToolUse.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' pre-tool-use"
timeout = 10

[[hooks.PostToolUse]]
matcher = "apply_patch"
[[hooks.PostToolUse.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' post-tool-use"
timeout = 10

[[hooks.Stop]]
[[hooks.Stop.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' stop"
timeout = 10

[[hooks.SessionEnd]]
[[hooks.SessionEnd.hooks]]
type = "command"
command = "'/work/agent'\\''s dir/hooks/cs/codex-hook.sh' session-end"
timeout = 3
BLOCK
    assert_eq "" "$(diff -u "$TEST_TMPDIR/expected" "$file")" "trusted hook bytes" || return 1
    assert_eq 600 "$(_profile_mode "$file")" || return 1
    touch -t 200101010000 "$file"
    local stamp
    stamp=$(perl -e 'print((stat shift)[9])' "$file")
    _codex_profile_ensure || return 1
    assert_eq "$stamp" "$(perl -e 'print((stat shift)[9])' "$file")" || return 1
    cat >> "$file" <<'STATE'
[hooks.state]
[hooks.state."/work/cs.config.toml:session_start:0:0"]
trusted_hash = "sha256:example"
[projects."/work/sample"]
trust_level = "trusted"
STATE
    cp "$file" "$TEST_TMPDIR/trusted"
    _codex_profile_ensure || return 1
    assert_eq "" "$(diff -u "$TEST_TMPDIR/trusted" "$file")" "keep trust records" || return 1
    _codex_profile_remove || return 1
    assert_not_exists "$file" "only Codex records remain" || return 1
}

test_codex_profile_preserves_settings() {
    local file="$HOME/.codex/cs.config.toml"
    mkdir -p "$HOME/.codex"
    printf 'model = "sample"\n\n# keep me\n' > "$file"
    chmod 644 "$file" || return 1
    assert_eq 644 "$(_profile_mode "$file")" "original profile mode" || return 1
    cp "$file" "$TEST_TMPDIR/expected"
    _codex_profile_ensure || return 1
    assert_eq 644 "$(_profile_mode "$file")" "profile mode after ensure" || return 1
    assert_output_contains "$(cat "$file")" 'codex-hook.sh' 'hooks missing from shared profile' || return 1
    printf '\n[other]\nvalue = 1' >> "$file"
    printf '\n[other]\nvalue = 1' >> "$TEST_TMPDIR/expected"
    _codex_profile_remove || return 1
    assert_eq 644 "$(_profile_mode "$file")" "profile mode after remove" || return 1
    assert_eq "" "$(diff -u "$TEST_TMPDIR/expected" "$file")" "preserve user bytes" || return 1
    cp "$file" "$TEST_TMPDIR/no-newline"
    _codex_profile_ensure || return 1
    assert_output_contains "$(cat "$file")" '^value = 1$' "separate the last setting" || return 1
    _codex_profile_remove || return 1
    assert_eq "" "$(diff -u "$TEST_TMPDIR/no-newline" "$file")" "restore missing newline" || return 1
    # Codex adds its trust records right after the block, with no blank line.
    _codex_profile_ensure || return 1
    printf '[hooks.state]\n' >> "$file"
    _codex_profile_remove || return 1
    assert_eq $'value = 1\n[hooks.state]' "$(tail -n 2 "$file")" "a line of its own for what follows" || return 1
}

test_codex_profile_refusals() {
    local file="$HOME/.codex/cs.config.toml" rc=0
    _codex_profile_ensure 2>"$TEST_TMPDIR/error" || rc=$?
    assert_eq 1 "$rc" 'missing Codex home' || return 1
    assert_not_exists "$HOME/.codex" || return 1
    mkdir "$HOME/.codex"
    echo '# custom codex-hook.sh' > "$file"
    rc=0
    _codex_profile_ensure 2>"$TEST_TMPDIR/error" || rc=$?
    assert_eq 1 "$rc" "custom command" || return 1
    assert_output_contains "$(cat "$TEST_TMPDIR/error")" 'cs.config.toml' || return 1
    assert_eq '# custom codex-hook.sh' "$(cat "$file")" || return 1
    mv "$file" "$file.saved"
    ln -s "$file.saved" "$file"
    rc=0
    _codex_profile_ensure 2>"$TEST_TMPDIR/error" || rc=$?
    assert_eq 1 "$rc" "symlink" || return 1
    assert_output_contains "$(cat "$TEST_TMPDIR/error")" 'symlink' || return 1
    rc=0
    CS_CLAUDE_DIR=$'/work/\nother' CODEX_HOME="$TEST_TMPDIR" _codex_profile_ensure 2>"$TEST_TMPDIR/error" || rc=$?
    assert_eq 1 "$rc" "control character" || return 1
}

run_test test_codex_profile_commands
run_test test_codex_profile_preserves_settings
run_test test_codex_profile_refusals
report_results
