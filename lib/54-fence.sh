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
    return 1
}

_fence_check() {
    local why
    if why=$(_fence_refusal "$@"); then
        error "$why"
    fi
}
