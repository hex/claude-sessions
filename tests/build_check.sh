#!/usr/bin/env bash
# ABOUTME: Rebuilds the staged tree without touching working files.
# ABOUTME: Reports each stale generated file checked by CI's build-sync job.
set -euo pipefail

case "${1:-}" in
    --help) echo "Usage: tests/build_check.sh"; exit 0 ;;
    "") ;;
    *) echo "build_check: unknown argument $1" >&2; exit 2 ;;
esac

scratch=$(mktemp -d "${TMPDIR:-/tmp}/cs-build-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
scratch=$(cd "$scratch" && pwd)
tree="$scratch/tree"
TMPDIR="$scratch" git checkout-index -a --prefix="$tree/" 2> "$scratch/checkout.log" || {
    cat "$scratch/checkout.log" >&2
    exit 1
}
(
    cd "$tree"
    TMPDIR="$scratch" bash build.sh
) > "$scratch/build.log" 2>&1 || { cat "$scratch/build.log" >&2; exit 1; }

# Compare against the index, including generated files absent from it.
files=(bin/cs hooks/cs-shared.sh hooks/cs-config.sh bin/cs-statusline install.sh)
for mod in "$tree"/mods/*/hooks/cs-config.ts; do
    [ -f "$mod" ] || continue
    files+=("${mod#"$tree"/}")
done
rc=0
for file in "${files[@]}"; do
    if TMPDIR="$scratch" git show ":$file" > "$scratch/staged" 2>/dev/null && cmp -s "$scratch/staged" "$tree/$file"; then
        continue
    fi
    printf 'build_check: %s is stale; run ./build.sh and stage it.\n' "$file"
    rc=1
done
exit "$rc"
