# ABOUTME: Detect whether this host can run a fenced job.
# ABOUTME: Probe sandbox-exec rather than relying on its presence on PATH.

_fence_platform() {
    if [ "$(uname -s)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
        printf 'darwin\n'
    else
        printf 'none\n'
    fi
}
