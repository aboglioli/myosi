#!/usr/bin/env bash
# Checks the installed packages against the expectations of each package list.
# A list <name>.txt may have a <name>.verify file next to it: one package per line, which must be
# installed, or, with a leading "!", must not be. This catches a repository that silently
# resolved a package to a different build than intended.
#
# Usage: verify-packages.sh <root> <packages-dir> <list-name>...

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

main() {
    local root=$1 packages_dir=$2 list expectation failed=0
    shift 2

    for list in "$@"; do
        [ -f "$packages_dir/$list.verify" ] || continue
        while read -r expectation; do
            if [[ $expectation == '!'* ]]; then
                ! rpm --root "$root" --query "${expectation#!}" > /dev/null 2>&1 \
                    || { echo "$list: ${expectation#!} must not be installed" >&2; failed=1; }
            else
                rpm --root "$root" --query "$expectation" > /dev/null 2>&1 \
                    || { echo "$list: $expectation must be installed" >&2; failed=1; }
            fi
        done < <(list_entries "$packages_dir/$list.verify")
    done
    return "$failed"
}

main "$@"
