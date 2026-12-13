#!/usr/bin/env bash
# Packs an initrd root into a reproducible compressed cpio archive.
#
# Usage: pack-initrd.sh <initrd-root> <output-file>
# Environment: SOURCE_DATE_EPOCH, BUILD_MODE (release: smallest initrd; dev: fast to build)

set -euo pipefail

readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:?set SOURCE_DATE_EPOCH}

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"

main() {
    local initrd_root=$1 output=$2
    mkdir -p "$(dirname "$output")"
    cd "$initrd_root"
    find . -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
    find . -print0 | sort -z \
        | cpio --null --create --format=newc --reproducible --quiet \
        | zstd "-$(initrd_zstd_level)" -T0 -q -o "$output"
}

main "$@"
