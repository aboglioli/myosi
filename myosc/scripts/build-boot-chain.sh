#!/usr/bin/env bash
# Builds the EFI system partition tree. Firmware starts our signed systemd-boot directly, with no shim:
# the signing certificate becomes the platform, key-exchange and database key of the host, so nothing
# signed by anyone else can boot. systemd-boot enrols the keys from the ESP when the firmware is in
# Secure Boot setup mode (automatically in a virtual machine, after a confirmation on hardware).
#
# Usage: build-boot-chain.sh <root> <esp-dir> <loader.conf>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/signing-keys.sh
source "$LIB_DIR/signing-keys.sh"
readonly ENROLLED_DATABASES=(PK KEK db)

install_boot_loader() {
    local root=$1 esp=$2
    install -D -m 0644 "$root/usr/lib/myosc/boot/$(boot_loader_file)" "$esp/EFI/BOOT/$(architecture_field efi_removable)"
    install -D -m 0644 "$root/usr/lib/myosc/boot/$(boot_loader_file)" "$esp/EFI/systemd/$(boot_loader_file)"
}

write_enrollment_keys() {
    local esp=$1 database guid keys_dir=$1/loader/keys/auto
    guid=$(uuidgen --sha1 --namespace @dns --name "$IMAGE_NAME-secure-boot")
    mkdir -p "$keys_dir"
    for database in "${ENROLLED_DATABASES[@]}"; do
        cert-to-efi-sig-list -g "$guid" "$BOOT_CERT" "$keys_dir/$database.esl"
        sign-efi-sig-list -g "$guid" -k "$BOOT_KEY" -c "$BOOT_CERT" \
            "$database" "$keys_dir/$database.esl" "$keys_dir/$database.auth" > /dev/null
        rm "$keys_dir/$database.esl"
    done
}

publish_certificate() {
    local esp=$1
    mkdir -p "$esp/keys"
    openssl x509 -in "$BOOT_CERT" -outform DER -out "$esp/keys/boot.der"
}

main() {
    local root=$1 esp=$2 loader_conf=$3
    require_signing_files "$BOOT_KEY" "$BOOT_CERT"
    install_boot_loader "$root" "$esp"
    install -D -m 0644 "$loader_conf" "$esp/loader/loader.conf"
    write_enrollment_keys "$esp"
    publish_certificate "$esp"
}

main "$@"
