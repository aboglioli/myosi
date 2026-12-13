#!/usr/bin/env bash
# Signs systemd-boot with the boot key and stores the signed copy in the root, where `myosc boot-sync`
# finds it. The package ships systemd-boot unsigned; Secure Boot only runs binaries signed by a key
# in the firmware database, which is our key once the host has enrolled it.
#
# Usage: sign-boot-loader.sh <root>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail

readonly BOOT_KEY=${BOOT_KEY:-/run/secrets/boot.key}
readonly BOOT_CERT=${BOOT_CERT:-/run/secrets/boot.crt}

main() {
    local root=$1
    mkdir -p "$root/usr/lib/myosc/boot"
    sbsign --key "$BOOT_KEY" --cert "$BOOT_CERT" \
        --output "$root/usr/lib/myosc/boot/systemd-bootx64.efi" \
        "$root/usr/lib/systemd/boot/efi/systemd-bootx64.efi"
}

main "$@"
