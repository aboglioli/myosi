#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

image=$(ls -t out/myos_*.raw | head -1)
disk=out/vm-disk.raw
vars=out/vm-ovmf-vars.fd
ovmf_dir=/usr/share/edk2/ovmf
root_password_hash=$(openssl passwd -6 "${MYOS_ROOT_PASSWORD:-myos}")

[ -f "$vars" ] || cp "$ovmf_dir/OVMF_VARS.fd" "$vars"
if [ ! -f "$disk" ] || [ "${1:-}" = fresh ]; then
    cp --sparse=always "$image" "$disk"
    truncate -s "${MYOS_DISK_SIZE:-24G}" "$disk"
fi

exec qemu-system-x86_64 \
    -machine q35 -accel kvm -cpu host -m 4096 -smp 4 \
    -drive "if=pflash,format=raw,readonly=on,file=$ovmf_dir/OVMF_CODE.fd" \
    -drive "if=pflash,format=raw,file=$vars" \
    -drive "file=$disk,format=raw,if=virtio" \
    -netdev user,id=net0,hostfwd=tcp::2222-:22 -device virtio-net-pci,netdev=net0 \
    -smbios "type=11,value=io.systemd.credential:passwd.hashed-password.root=$root_password_hash" \
    -nographic
