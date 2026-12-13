#!/usr/bin/env bash
# Signs systemd-boot with the boot key and stores the signed copy in the root, where `myosc boot-sync`
# finds it. The package ships systemd-boot unsigned; Secure Boot only runs binaries signed by a key
# in the firmware database, which is our key once the host has enrolled it.
#
# Usage: sign-boot-loader.sh <root>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/signing-keys.sh
source "$LIB_DIR/signing-keys.sh"

main() {
    local root=$1
    require_signing_files "$BOOT_KEY" "$BOOT_CERT"
    mkdir -p "$root/usr/lib/myosc/boot"
    sbsign --key "$BOOT_KEY" --cert "$BOOT_CERT" \
        --output "$root/usr/lib/myosc/boot/$(boot_loader_file)" \
        "$root/usr/lib/systemd/boot/efi/$(boot_loader_file)"
}

main "$@"
