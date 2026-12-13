#!/usr/bin/env bash
# Writes the disk image with systemd-repart. The definitions are the ones the running system uses on first
# boot (config/partitions); the disk-image/ extras add this build's content to the partitions it ships.
# The two verity partitions take their UUIDs from the root hash, as the Discoverable Partitions
# Specification expects, so the booted system can match them to the hash on the kernel command line.
#
# Usage: build-disk-image.sh <esp-dir> <sealed-root-dir> <partitions-dir> <output-dir>
# Environment: VERSION

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"

readonly VERSION=${VERSION:?set VERSION}

render_definitions() {
    local partitions=$1 root_uuid=$2 verity_uuid=$3 output=$4 extras name
    mkdir -p "$output"
    for extras in "$partitions"/disk-image/*.conf; do
        name=$(basename "$extras")
        {
            cat "$partitions/$name"
            sed -e "s/{{ROOT_UUID}}/$root_uuid/" -e "s/{{VERITY_UUID}}/$verity_uuid/" "$extras"
        } > "$output/$name"
    done
}

main() {
    local esp=$1 sealed_root=$2 partitions=$3 output_dir=$4
    local root_hash root_uuid verity_uuid workdir output
    output=$output_dir/$(artifact_name "$VERSION" .raw)
    root_hash=$(cat "$sealed_root/root.hash")
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    workdir=$(mktemp -d)
    mkdir -p "$workdir/root/blocks"
    cp -R "$esp" "$workdir/root/esp"
    cp "$sealed_root/root.erofs" "$sealed_root/root.verity" "$sealed_root/root.verity-sig" "$workdir/root/blocks/"
    render_definitions "$partitions" "$root_uuid" "$verity_uuid" "$workdir/definitions"

    mkdir -p "$(dirname "$output")"
    systemd-repart --definitions="$workdir/definitions" --root="$workdir/root" \
        --empty=create --size=auto --offline=yes --seed="$root_uuid" \
        --dry-run=no --json=off "$output"
    rm -rf "$workdir"
}

main "$@"
