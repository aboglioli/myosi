#!/usr/bin/env bash
# Packs an initrd root into a reproducible compressed cpio archive.
#
# Usage: pack-initrd.sh <initrd-root> <output-file>
# Environment: SOURCE_DATE_EPOCH

set -euo pipefail

readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:?set SOURCE_DATE_EPOCH}

main() {
    local initrd_root=$1 output=$2
    mkdir -p "$(dirname "$output")"
    cd "$initrd_root"
    find . -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
    find . -print0 | sort -z \
        | cpio --null --create --format=newc --reproducible --quiet \
        | zstd -19 -T0 -q -o "$output"
}

main "$@"
