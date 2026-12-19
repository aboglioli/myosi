#!/usr/bin/env bash
# Fails when a build script runs a dnf package operation itself. A raw
# `dnf5 --installroot=` fetches its own repository metadata, so it can
# resolve against another mirror state than the base did, and it ignores
# WithRecommends=. sysext_install and sysext_remove wrap mkosi's own helpers,
# which reuse the one metadata snapshot and the image's settings.
#
# Usage: check-package-operations.sh    (from the repository root)

set -euo pipefail

readonly BUILD_SCRIPTS=(mkosi.postinst mkosi.finalize mkosi.shared mkosi.images)
readonly OPERATION='(^|[^[:alnum:]_./-])dnf5?[[:space:]]+([^[:space:]]+[[:space:]]+)*(install|remove|upgrade|reinstall|swap|distro-sync)([[:space:]]|$)'

main() {
    local hits
    hits=$(grep -rnE "$OPERATION" "${BUILD_SCRIPTS[@]}" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
    if [ -n "$hits" ]; then
        echo "check: raw dnf package operation; use sysext_install or sysext_remove:" >&2
        echo "$hits" >&2
        exit 1
    fi
    echo "no raw dnf package operations in build scripts"
}

main "$@"
