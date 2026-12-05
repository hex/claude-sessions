# ABOUTME: Status line enable/disable and terminal light/dark theme + background detection.
# ABOUTME: Backs 'cs -statusline' and 'cs -detect-theme'.

# Strip the statusLine registration when (and only when) it points at
# cs-statusline; a status line the user configured themselves is left alone.
# Returns 0 when stripped, 1 when absent or foreign, 2 when the write failed.
_strip_statusline_registration() {
    local settings_file="$1"
    [ -f "$settings_file" ] || return 1
    jq -e '.statusLine.command // "" | endswith("/cs-statusline")' "$settings_file" >/dev/null 2>&1 || return 1
    cs_settings_update "$settings_file" jq \
        'if (.statusLine.command // "" | endswith("/cs-statusline")) then del(.statusLine) else . end' \
        2>/dev/null || return 2
}

# endswith("/cs-subagent-statusline") never matches "/cs-statusline", so this
# stripper and _strip_statusline_registration cannot cross-fire on each other's
# registration. Returns 0 stripped, 1 foreign-or-absent, 2 write failure.
_strip_subagent_statusline_registration() {
    local settings_file="$1"
    [ -f "$settings_file" ] || return 1
    jq -e '.subagentStatusLine.command // "" | endswith("/cs-subagent-statusline")' \
        "$settings_file" >/dev/null 2>&1 || return 1
    cs_settings_update "$settings_file" jq \
        'if (.subagentStatusLine.command // "" | endswith("/cs-subagent-statusline")) then del(.subagentStatusLine) else . end' \
        2>/dev/null || return 2
}

# The installer remembers a declined status-line prompt here so `cs -update`
# stops asking; enable clears it, disable sets it (KEEP IN SYNC with install.sh).
_statusline_declined_marker() {
    local dir
    dir=$(_cs_config_dir) || return 1
    echo "$dir/statusline-declined"
}

# The rounded capsule caps are the bar's one private-use glyph, so nothing
# draws them until this machine has said its font has them. The answer lives
# here, per machine; bin/cs-statusline reads it before every render (KEEP THE
# PATH IN SYNC with _caps_file there and with install.sh).
_statusline_caps_file() {
    local dir
    dir=$(_cs_config_dir) || return 1
    echo "$dir/statusline-caps"
}

# Record the answer in the caps file; guarded like the declined marker so an
# unwritable config dir reports instead of aborting under errexit. Prints
# nothing itself.
_statusline_caps_write() {  # on|off, caps file -> 0 written, 1 not
    mkdir -p "$(dirname "$2")" 2>/dev/null && { printf '%s\n' "$1" > "$2"; } 2>/dev/null
}

# Show the caps and ask whether they render. Only for an attached terminal:
# the caller decides what a non-interactive run does. Sets _CAPS_ANSWER to
# on or off; enter means on, since the person is looking at the sample.
_statusline_caps_ask() {
    printf '\n  %s\n' "$(printf '\xee\x82\xb6')cs-statusline$(printf '\xee\x82\xb4')"
    _CAPS_ANSWER=""
    while :; do
        echo -en "Do the ends of that capsule render as rounded shapes (not boxes)? [y/n] "
        if ! read -n 1 -r; then echo ""; break; fi
        echo ""
        case "$REPLY" in
            [Yy]) _CAPS_ANSWER=on; break ;;
            [Nn]) _CAPS_ANSWER=off; break ;;
        esac
    done
}

# Register or remove the cs-statusline entry in Claude Code's settings.json.
# enable overwrites whatever is registered (the command is explicit consent);
# disable strips only a cs-statusline registration, never a foreign one.
run_statusline_cmd() {
    local action="${1:-}"
    local settings="${CS_CLAUDE_DIR:-$HOME/.claude}/settings.json"
    local declined=""
    # With no folder for cs's records it stays empty: enable clears nothing
    # and disable records nothing, and says so.
    if ! declined=$(_statusline_declined_marker); then declined=""; fi
    local bin="$HOME/.local/bin/cs-statusline"
    local subbin="$HOME/.local/bin/cs-subagent-statusline"
    command -v jq >/dev/null 2>&1 || error "jq is required for cs -statusline"
    case "$action" in
        enable)
            [ -x "$bin" ] || warn "cs-statusline binary not found at $bin (run install.sh first)"
            [ -x "$subbin" ] || warn "cs-subagent-statusline binary not found at $subbin (run install.sh first)"
            mkdir -p "$(dirname "$settings")"
            # refreshInterval 60 repaints an idle bar once a minute, which keeps
            # the context-pct heartbeat fresh for a conversation with no lock.
            # Each tick on Claude Code 2.1.286 lists every process with
            # `ps -A`; at 1 s a dozen sessions together hit the process limit.
            if cs_settings_update "$settings" jq --arg cmd "$bin" --arg subcmd "$subbin" \
                '.statusLine = {type: "command", command: $cmd, refreshInterval: 60}
                 | .subagentStatusLine = {type: "command", command: $subcmd}' \
                2>/dev/null; then
                [ -z "$declined" ] || rm -f "$declined"
                info "Registered cs-statusline as the Claude Code status line"
                info "Registered cs-subagent-statusline for the agent panel rows"
                info "Claude Code reads both at startup: restart it to see them."
            else
                error "$CS_SETTINGS_ERROR"
            fi
            ;;
        disable)
            [ -f "$settings" ] || { info "No settings.json; nothing to disable."; return 0; }
            # A file jq cannot parse would read below as "not cs-statusline";
            # it holds no answer either way, so say what is wrong with it.
            cs_settings_check "$settings" || error "$CS_SETTINGS_ERROR"
            # Capture each stripper's exit code with `|| rc=$?`: a bare call
            # returning non-zero (foreign or absent registration) would trip
            # `set -e` before the following case ran, aborting the second strip.
            local slrc=0 subrc=0
            _strip_statusline_registration "$settings" || slrc=$?
            case $slrc in
                0) info "Removed the cs-statusline registration" ;;
                1) info "Status line is not cs-statusline; leaving it untouched." ;;
                *) error "Could not update $settings" ;;
            esac
            _strip_subagent_statusline_registration "$settings" || subrc=$?
            case $subrc in
                0) info "Removed the cs-subagent-statusline registration" ;;
                1) : ;;
                *) error "Could not update $settings" ;;
            esac
            # Guarded for the reason install.sh documents: this runs under
            # errexit, so an unwritable config dir would abort after the
            # registration was already stripped, leaving the command half done
            # and exiting non-zero.
            if [ -z "$declined" ]; then
                warn "Status line disabled, but the choice could not be recorded: $CS_NO_CONFIG_DIR"
                warn "  cs -update will ask again next release."
            elif mkdir -p "$(dirname "$declined")" 2>/dev/null \
                && touch "$declined" 2>/dev/null; then
                info "cs -update won't offer the status line again; cs -statusline enable re-registers it."
            else
                warn "Status line disabled, but the choice could not be recorded in $declined"
                warn "  cs -update will ask again next release."
            fi
            ;;
        caps)
            local answer="${2:-}"
            case "$answer" in
                on|off) ;;
                ask)
                    cs_interactive || error "cs -statusline caps ask needs a terminal; use caps on|off"
                    _statusline_caps_ask
                    answer="$_CAPS_ANSWER"
                    [ -n "$answer" ] || error "No answer recorded; run cs -statusline caps on|off"
                    ;;
                *) error "Usage: cs -statusline caps on|off|ask" ;;
            esac
            local caps_file
            caps_file=$(_statusline_caps_file) || error "Could not record the answer: $CS_NO_CONFIG_DIR"
            if _statusline_caps_write "$answer" "$caps_file"; then
                info "Capsule caps: $answer (recorded in $caps_file)"
                info "Claude Code repaints the bar on its next refresh."
            else
                error "Could not record the answer in $caps_file"
            fi
            ;;
        *)
            error "Usage: cs -statusline enable|disable|caps on|off|ask"
            ;;
    esac
}

# Classify a COLORFGBG value ("fg;bg" or Konsole's "fg;default;bg") as
# light/dark by its background index; unknown when unparseable.
_theme_from_colorfgbg() {
    local bg="${1##*;}"
    case "$bg" in
        7|9|1[0-5]) echo "light" ;;
        [0-8])      echo "dark" ;;
        *)          echo "unknown" ;;
    esac
}

# Wrap an escape sequence for tmux DCS passthrough so it reaches the OUTER
# terminal instead of being answered by tmux itself: bracket with `\ePtmux;` …
# `\e\\` and double every ESC in the payload. Requires `allow-passthrough on`
# in the user's tmux; without it tmux drops the sequence and the query times out.
# Handles arbitrary multi-ESC payloads (e.g. an ST-terminated OSC query).
_tmux_passthrough() {
    local seq="$1"
    local escaped=${seq//$'\033'/$'\033\033'}
    printf '\033Ptmux;%s\033\\' "$escaped"
}

# Classify an OSC 11 reply body (e.g. "rgb:fafa/f8f8/f2f2") by BT.709
# luminance and report the parsed 8-bit RGB alongside it. Pure string logic,
# no tty I/O, so it is unit-testable independent of a real terminal — unlike
# the query itself, which can't be exercised without a pty. Echoes
# "<light|dark> <r>;<g>;<b>" on success, "unknown" if the reply doesn't parse.
_parse_osc11_reply() {
    local reply="$1" rgb r4 g4 b4 r g b lum
    rgb="${reply#*rgb:}"
    if [ "$rgb" = "$reply" ]; then
        echo "unknown"
        return
    fi
    IFS=/ read -r r4 g4 b4 <<< "$rgb"
    r4="${r4:0:2}"; g4="${g4:0:2}"; b4="${b4:0:2}"
    case "$r4$g4$b4" in
        *[!0-9a-fA-F]*|"") echo "unknown"; return ;;
    esac
    r=$((16#$r4)); g=$((16#$g4)); b=$((16#$b4))
    # BT.709 luminance scaled by 10000; threshold is 0.5 * 255 * 10000.
    lum=$((2126 * r + 7152 * g + 722 * b))
    if [ "$lum" -ge 1275000 ]; then
        echo "light $r;$g;$b"
    else
        echo "dark $r;$g;$b"
    fi
}

# Query the terminal background via OSC 11. Safe only while cs owns the tty
# (before claude takes over stdin). With a "tmux" argument the query is
# wrapped for DCS passthrough so it reaches the real outer terminal from
# inside a tmux pane. Echoes _parse_osc11_reply's result.
_theme_from_osc11() {
    local via_tmux="${1:-}"
    # All I/O below is on /dev/tty, and every caller captures this function's
    # stdout via $(...), which makes fd 1 a pipe. So gate on stdin — a tty in an
    # interactive launch, and command substitution leaves it untouched — and on
    # /dev/tty being present, never on stdout.
    if [ ! -t 0 ] || [ ! -e /dev/tty ]; then
        echo "unknown"
        return
    fi
    local saved reply="" query
    query=$'\033]11;?\033\\'
    [ "$via_tmux" = "tmux" ] && query=$(_tmux_passthrough "$query")
    saved=$(stty -g < /dev/tty 2>/dev/null) || { echo "unknown"; return; }
    stty raw -echo < /dev/tty 2>/dev/null
    printf '%s' "$query" > /dev/tty
    IFS= read -r -t 1 -d '\' reply < /dev/tty 2>/dev/null || true
    stty "$saved" < /dev/tty 2>/dev/null
    _parse_osc11_reply "$reply"
}

# Detect the terminal theme plus, when known, the real background RGB. The
# OSC 11 query comes first because it asks the live terminal; COLORFGBG is
# only a fallback since tmux panes inherit it from the tmux server's
# start-time environment, where it goes stale across theme changes (observed:
# 15;0 under a light terminal). Only the OSC 11 path ever learns the actual
# RGB — the OS-appearance and COLORFGBG fallbacks classify light/dark without
# it. Echoes "<theme>" or "<theme> <r>;<g>;<b>" when the RGB is known.
detect_term_theme_and_bg() {
    local out
    if [ -n "${TMUX:-}" ]; then
        # Under tmux the real background can arrive on either of two OSC 11
        # channels, and which one answers depends on the tmux version. tmux
        # that proxies OSC 11 forwards a plain query to the client terminal, so
        # the plain query returns the true background and a DCS-passthrough
        # response never round-trips back to the pane. tmux that does not proxy
        # answers the plain query with its own default (black) and only the
        # passthrough reaches the real terminal. So try the plain query first
        # and trust any non-black RGB; a pure-black reply is tmux's own default,
        # indistinguishable from a genuine black background, so drop it and try
        # passthrough, then classify by OS appearance (which carries no RGB, so
        # the trailing gradient fails closed rather than fading toward black).
        out=$(_theme_from_osc11)
        [[ "$out" == *" 0;0;0" ]] && out="unknown"
        [ "$out" = "unknown" ] && out=$(_theme_from_osc11 tmux)
        [ "$out" = "unknown" ] && out=$(_theme_from_os_appearance)
    else
        out=$(_theme_from_osc11)
        if [ "$out" = "unknown" ] && [ -n "${COLORFGBG:-}" ]; then
            out=$(_theme_from_colorfgbg "$COLORFGBG")
        fi
        # A terminal that answers no OSC 11 query and exports no COLORFGBG
        # (Terminal.app) would otherwise stay unknown, and unknown leaves cs on
        # its dark default — the wrong way round on a light terminal. This is
        # the same last rung the tmux path already has, so the order matches
        # what tui/src/theme.rs documents. Off macOS the probe reports unknown
        # and the classification is unchanged.
        [ "$out" = "unknown" ] && out=$(_theme_from_os_appearance)
    fi
    echo "$out"
}

# Thin wrapper over detect_term_theme_and_bg that keeps the original
# single-word contract (`cs -detect-theme`, and any caller that only needs the
# light/dark/unknown classification, not the RGB).
detect_term_theme() {
    local out
    out=$(detect_term_theme_and_bg)
    echo "${out%% *}"
}

# Detect the terminal theme (and its real background RGB when known) while cs
# still owns the tty, and export both for the statusline, hooks, and the session
# launched next. A no-op when CS_TERM_THEME is already set, so a manual override
# or an earlier detection wins. The OSC query must run here, never from a hook,
# where its reply would race into claude's input stream.
# Record the launch measurement where a pane cs did not launch can find it.
#
# Launch is the only moment cs owns the tty and can run the OSC 11 query, and
# that measurement reaches children only through the environment — which an
# agent-teams teammate, spawned straight off the tmux server, never inherits.
# It then falls to the dark default and draws a dark bar on a light terminal.
#
# The key is the tmux CLIENT tty (cs's own tty outside tmux), because that is
# the identity any pane can ask tmux for over the socket. It is also what makes
# this safe where a tmux session variable was not: a session variable is shared
# by every pane whatever terminal they are on, while re-attaching from a
# different terminal changes this key, so the lookup misses rather than
# returning a stale answer. Best-effort throughout: a launch must never fail
# because a cache could not be written.
_write_term_cache() {
    local theme="$1" rgb="$2" tty key dir
    if [ -n "${TMUX:-}" ]; then
        tty=$(tmux display-message -p '#{client_tty}' 2>/dev/null) || tty=""
    else
        tty=$(tty 2>/dev/null) || tty=""
    fi
    [ -n "$tty" ] || return 0
    key=${tty#/dev/}; key=${key//\//-}
    case "$key" in ''|*[!A-Za-z0-9._-]*|.|..) return 0 ;; esac
    dir="$HOME/.cache/cs/term"
    mkdir -p "$dir" 2>/dev/null || return 0
    # `theme rgb epoch`, rgb as `-` when there is none: the render refuses an
    # entry older than twelve hours by that epoch (KEEP IN SYNC with
    # _sl_theme_from_client_cache in bin/cs-statusline).
    { printf '%s %s %s\n' "$theme" "${rgb:--}" "$(date +%s)" > "$dir/$key"; } 2>/dev/null || true
    return 0
}

_export_term_theme() {
    [ -n "${CS_TERM_THEME:-}" ] && return 0
    local out theme
    out=$(detect_term_theme_and_bg)
    theme="${out%% *}"
    [ "$theme" = "unknown" ] && return 0
    # Export the detected theme so cs's own UI and the TUI picker (both cs
    # children) render with the right palette. CS_TERM_THEME_AUTO is a bare
    # presence marker: it flags that CS_TERM_THEME came from launch auto-detection
    # rather than an explicit user pin, so the statusline knows it may override
    # the launch theme when the terminal itself reports a different one. A
    # user-set CS_TERM_THEME returned above and carries no marker, so it stays a
    # hard override everywhere.
    export CS_TERM_THEME="$theme"
    export CS_TERM_THEME_AUTO=1
    # A background already set is the user's: CS_TERM_BG_RGB_PINNED tells the
    # statusline so, which the theme's auto marker beside it would not.
    if [ -n "${CS_TERM_BG_RGB:-}" ]; then
        export CS_TERM_BG_RGB_PINNED=1
    elif [[ "$out" == *" "* ]]; then
        export CS_TERM_BG_RGB="${out#* }"
    fi
    _write_term_cache "$theme" "${CS_TERM_BG_RGB:-}"
}

# macOS reports dark mode by the presence of the AppleInterfaceStyle key;
# the key is absent in light mode (including auto mode while light). KEEP IN SYNC
# with the classification in bin/cs-statusline's own ladder.
_theme_from_os_appearance() {
    [[ "$OSTYPE" == darwin* ]] || { echo "unknown"; return; }
    if defaults read -g AppleInterfaceStyle >/dev/null 2>&1; then
        echo "dark"
    else
        echo "light"
    fi
}

