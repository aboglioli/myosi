#!/usr/bin/env bash
# Copies configuration overlays onto an installed root, in order, filling in the image identity.
#
# Usage: apply-overlay.sh <root> <overlay>...
# Environment: VERSION

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/overlay.sh
source "$LIB_DIR/overlay.sh"

readonly VERSION=${VERSION:?set VERSION}

main() {
    local root=$1 overlay
    shift
    for overlay in "$@"; do
        apply_overlay "$overlay" "$root" IMAGE_NAME IMAGE_ARCH RELEASE_URL FEDORA_RELEASE VERSION
    done
}

main "$@"
