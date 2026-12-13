#!/usr/bin/env bash
# Prints the version of the kernel installed in a root directory.
#
# Usage: print-kernel-version.sh <root>

set -euo pipefail

main() {
    local root=$1
    find "$root/usr/lib/modules" -mindepth 1 -maxdepth 1 -printf '%f\n' | head -1
}

main "$@"
