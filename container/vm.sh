#!/usr/bin/env bash
# Boots the newest image from out/ in qemu with UEFI firmware and a serial console.
# The root password is set through a systemd credential, so first boot does not prompt for it.
#
# Usage: vm.sh [fresh]
#   fresh   start from a new copy of the image instead of the previous VM disk
#
# Environment (all optional):
#   MYOS_ROOT_PASSWORD   root password, default: myos
#   MYOS_DISK_SIZE       size of the VM disk, default: 32G
#
# Build the image with EXTRA_CMDLINE="console=ttyS0" to see the boot on the serial console.

set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

readonly OUTPUT_DIR=out
readonly DISK=$OUTPUT_DIR/vm-disk.raw
readonly FIRMWARE_VARIABLES=$OUTPUT_DIR/vm-firmware-variables.fd
readonly FIRMWARE_DIR=/usr/share/edk2/ovmf

newest_image() {
    find "$OUTPUT_DIR" -name 'myos_*.raw' -printf '%T@ %p\n' | sort -nr | head -1 | cut -d' ' -f2
}

prepare_disk() {
    local mode=${1:-}
    if [ ! -f "$DISK" ] || [ "$mode" = fresh ]; then
        cp --sparse=always "$(newest_image)" "$DISK"
        truncate --size="${MYOS_DISK_SIZE:-32G}" "$DISK"
    fi
    [ -f "$FIRMWARE_VARIABLES" ] || cp "$FIRMWARE_DIR/OVMF_VARS.fd" "$FIRMWARE_VARIABLES"
}

main() {
    local root_password_hash
    root_password_hash=$(openssl passwd -6 "${MYOS_ROOT_PASSWORD:-myos}")
    prepare_disk "${1:-}"

    exec qemu-system-x86_64 \
        -machine q35 -accel kvm -cpu host -m 4096 -smp 4 \
        -drive "if=pflash,format=raw,readonly=on,file=$FIRMWARE_DIR/OVMF_CODE.fd" \
        -drive "if=pflash,format=raw,file=$FIRMWARE_VARIABLES" \
        -drive "file=$DISK,format=raw,if=virtio" \
        -netdev user,id=net0,hostfwd=tcp::2222-:22 -device virtio-net-pci,netdev=net0 \
        -smbios "type=11,value=io.systemd.credential:passwd.hashed-password.root=$root_password_hash" \
        -nographic
}

main "$@"
