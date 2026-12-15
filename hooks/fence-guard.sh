#!/bin/bash
# ABOUTME: Fenced launch callbacks use only the session and paths from settings.
# ABOUTME: Keep idle PostToolUse and Stop free of a cs startup.
set -euo pipefail
mode=$1 session=$2 requests=$3 claim=$4

drain() {
    [ ! -L "$requests" ] || exit 1
    for request in "$requests"/*; do
        [ -e "$request" ] || [ -L "$request" ] || continue
        case "${request##*/}" in .*) continue ;; esac
        exec cs -commit-requests "$session"
    done
}

case "$mode" in
    post|stop) drain ;;
    *) exit 2 ;;
esac
