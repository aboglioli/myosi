#!/usr/bin/env bash
# Packs an initrd root into a reproducible compressed cpio archive.
#
# Usage: pack-initrd.sh <initrd-root> <output-file>
# Environment: SOURCE_DATE_EPOCH, BUILD_MODE (release: smallest initrd; dev: fast to build)

set -euo pipefail

readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:?set SOURCE_DATE_EPOCH}
readonly BUILD_MODE=${BUILD_MODE:-release}

zstd_level() {
    case $BUILD_MODE in
        release) echo 19 ;;
        dev) echo 3 ;;
        *) echo "Unknown BUILD_MODE '$BUILD_MODE' (release or dev)" >&2; return 1 ;;
    esac
}

main() {
    local initrd_root=$1 output=$2
    mkdir -p "$(dirname "$output")"
    cd "$initrd_root"
    find . -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
    find . -print0 | sort -z \
        | cpio --null --create --format=newc --reproducible --quiet \
        | zstd "-$(zstd_level)" -T0 -q -o "$output"
}

main "$@"
