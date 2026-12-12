#!/usr/bin/env bash
# Builds the EFI system partition tree: Fedora's signed shim, then systemd-boot signed with our key.
# shim only loads a second stage named grubx64.efi from its own folder, hence that name.
#
# Usage: build-boot-chain.sh <root> <esp-dir> <loader.conf>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail

readonly BOOT_KEY=${BOOT_KEY:-/run/secrets/boot.key}
readonly BOOT_CERT=${BOOT_CERT:-/run/secrets/boot.crt}

install_shim() {
    local root=$1 esp=$2 shim_dir
    shim_dir=$(echo "$root"/usr/lib/efi/shim/*/EFI/fedora)
    install -D -m 0644 "$shim_dir/shimx64.efi" "$esp/EFI/BOOT/BOOTX64.EFI"
    install -D -m 0644 "$shim_dir/mmx64.efi" "$esp/EFI/BOOT/mmx64.efi"
}

install_signed_systemd_boot() {
    local root=$1 esp=$2
    mkdir -p "$esp/EFI/BOOT" "$esp/EFI/systemd"
    sbsign --key "$BOOT_KEY" --cert "$BOOT_CERT" \
        --output "$esp/EFI/BOOT/grubx64.efi" "$root/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
    cp "$esp/EFI/BOOT/grubx64.efi" "$esp/EFI/systemd/systemd-bootx64.efi"
}

publish_certificate_for_enrollment() {
    local esp=$1
    mkdir -p "$esp/keys"
    openssl x509 -in "$BOOT_CERT" -outform DER -out "$esp/keys/boot.der"
}

main() {
    local root=$1 esp=$2 loader_conf=$3
    install_shim "$root" "$esp"
    install_signed_systemd_boot "$root" "$esp"
    install -D -m 0644 "$loader_conf" "$esp/loader/loader.conf"
    publish_certificate_for_enrollment "$esp"
}

main "$@"
