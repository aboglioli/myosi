#!/usr/bin/env bash
# Copies the root configuration overlay onto an installed root, filling in the image identity.
#
# Usage: apply-overlay.sh <overlay> <root>
# Environment: VERSION

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/overlay.sh
source "$LIB_DIR/overlay.sh"

readonly VERSION=${VERSION:?set VERSION}

main() {
    apply_overlay "$1" "$2" IMAGE_NAME IMAGE_ARCH RELEASE_URL FEDORA_RELEASE VERSION
}

main "$@"
