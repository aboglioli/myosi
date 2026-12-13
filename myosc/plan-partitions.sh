#!/usr/bin/env bash
# Shows how first boot would partition a disk of a given size, using the definitions in config/partitions.
# It runs systemd-repart in dry-run mode on a resized copy of the newest image, so the table is what
# a real first boot decides. Use it to tune the slot sizes and weights.
#
# Usage: plan-partitions.sh <disk-size> [image]
#   plan-partitions.sh 128G

set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh

WORKDIR=$(mktemp -d)
readonly WORKDIR
trap 'rm -rf "$WORKDIR"' EXIT

newest_image() {
    find out -name "${IMAGE_NAME}_*.raw" -printf '%T@ %p\n' | sort -nr | head -1 | cut -d' ' -f2
}

definitions_with_local_key() {
    mkdir -p "$WORKDIR/definitions"
    for definition in config/partitions/*.conf; do
        sed "s#^KeyFile=.*#KeyFile=$PWD/keys/data.key#" "$definition" > "$WORKDIR/definitions/$(basename "$definition")"
    done
}

main() {
    local disk_size=${1:?usage: plan-partitions.sh <disk-size> [image]}
    local image=${2:-$(newest_image)}

    cp --sparse=always "$image" "$WORKDIR/disk.raw"
    definitions_with_local_key

    systemd-repart --definitions="$WORKDIR/definitions" --size="$disk_size" --offline=yes --dry-run=yes "$WORKDIR/disk.raw"
}

main "$@"
