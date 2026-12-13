#!/usr/bin/env bash
# Completes an installed initrd root: configuration overlay, partition definitions, boot entry points.
#
# Usage: assemble-initrd.sh <initrd-root> <overlay-dir> <partitions-dir>

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/overlay.sh
source "$LIB_DIR/overlay.sh"

copy_partition_definitions() {
    local initrd_root=$1 partitions=$2
    mkdir -p "$initrd_root/usr/lib/repart.d"
    cp "$partitions"/*.conf "$initrd_root/usr/lib/repart.d/"
}

add_boot_entry_points() {
    local initrd_root=$1
    ln -sf usr/lib/systemd/systemd "$initrd_root/init"
    printf 'NAME="%s initrd"\nID=%s\n' "$IMAGE_NAME" "$IMAGE_NAME" > "$initrd_root/etc/initrd-release"
    mkdir -p "$initrd_root/usr/share/myosc/keys"
}

enable_overlay_units() {
    local initrd_root=$1 overlay=$2 unit
    for unit in "$overlay"/usr/lib/systemd/system/*.{service,mount}; do
        systemctl --root="$initrd_root" enable "$(basename "$unit")"
    done
}

main() {
    local initrd_root=$1 overlay=$2 partitions=$3
    apply_overlay "$overlay" "$initrd_root" IMAGE_NAME
    copy_partition_definitions "$initrd_root" "$partitions"
    add_boot_entry_points "$initrd_root"
    enable_overlay_units "$initrd_root" "$overlay"
}

main "$@"
