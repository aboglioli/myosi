#!/usr/bin/env bash
# Lints the GitHub workflows with actionlint, from a pinned container image,
# and requires every action to be pinned to a commit: a tag can be moved to
# other code after it was reviewed, a commit cannot.
#
# Usage: check-workflows.sh    (from the repository root; needs podman)
# Environment: ACTIONLINT_IMAGE

set -euo pipefail

readonly ACTIONLINT_IMAGE=${ACTIONLINT_IMAGE:-docker.io/rhysd/actionlint:1.7.9}

main() {
    local unpinned
    unpinned=$(grep -nE '^\s*(- )?uses:' .github/workflows/*.yml | grep -vE 'uses: [^@ ]+@[0-9a-f]{40}( |$)' || true)
    if [ -n "$unpinned" ]; then
        echo "check: an action is not pinned to a commit:" >&2
        echo "$unpinned" >&2
        exit 1
    fi
    podman run --rm --security-opt label=disable --volume "$PWD:/repo:ro" --workdir /repo "$ACTIONLINT_IMAGE"
    echo "workflows lint clean"
}

main "$@"
