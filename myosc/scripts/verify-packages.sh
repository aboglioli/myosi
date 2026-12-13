#!/usr/bin/env bash
# Checks the installed packages against the expectations of each package list.
# A verify file lists one package per line, which must be installed, or, with a leading "!", must not be. This catches a repository that silently
# resolved a package to a different build than intended.
#
# Usage: verify-packages.sh <root> <verify-file>...

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

main() {
    local root=$1 file expectation failed=0
    shift

    for file in "$@"; do
        while read -r expectation; do
            if [[ $expectation == '!'* ]]; then
                ! rpm --root "$root" --query "${expectation#!}" > /dev/null 2>&1 \
                    || { echo "$file: ${expectation#!} must not be installed" >&2; failed=1; }
            else
                rpm --root "$root" --query "$expectation" > /dev/null 2>&1 \
                    || { echo "$file: $expectation must be installed" >&2; failed=1; }
            fi
        done < <(list_entries "$file")
    done
    return "$failed"
}

main "$@"
