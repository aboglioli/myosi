#!/usr/bin/env bash
# Builds the signed unified kernel image: kernel, initrd and a command line that pins the verity root hash.
#
# The image also carries a signed TPM policy for the kernel, so a TPM-sealed disk key keeps unlocking
# after every update that is signed with the same key.
#
# Usage: build-uki.sh <root> <initrd> <microcode> <root-hash-file> <root-signature> <esp-dir> <cmdline-file>...
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt),
#              PCR_KEY (default: /run/secrets/pcr.key), EXTRA_CMDLINE (optional, appended last)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/signing-keys.sh
source "$LIB_DIR/signing-keys.sh"
# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"
# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"
readonly VERSION=${VERSION:?set VERSION}
readonly EXTRA_CMDLINE=${EXTRA_CMDLINE:-}

command_line() {
    local root_hash_file=$1
    shift
    printf '%s roothash=%s %s' \
        "$(list_entries "$@" | tr '\n' ' ')" "$(cat "$root_hash_file")" "$EXTRA_CMDLINE"
}

build_signature_initrd() {
    local signature=$1 workdir
    workdir=$(mktemp -d)
    install -m 0444 "$signature" "$workdir/root.hash.p7s"
    (cd "$workdir" && echo root.hash.p7s | cpio --create --format=newc --reproducible --quiet) > "$workdir.cpio"
    echo "$workdir.cpio"
}

main() {
    local root=$1 initrd=$2 microcode=$3 root_hash_file=$4 root_signature=$5 esp=$6
    shift 6
    local kver efi_dir pcr_public_key signature_initrd output
    require_signing_files "$BOOT_KEY" "$BOOT_CERT" "$PCR_KEY"
    kver=$(installed_kernel_version "$root")
    efi_dir=$root/usr/lib/systemd/boot/efi
    pcr_public_key=$(mktemp)
    openssl pkey -in "$PCR_KEY" -pubout -out "$pcr_public_key"

    signature_initrd=$(build_signature_initrd "$root_signature")

    output=$esp/EFI/Linux/$(artifact_name "$VERSION" .efi)
    mkdir -p "$(dirname "$output")"
    ukify build \
        --linux="$root/usr/lib/modules/$kver/vmlinuz" \
        --microcode="$microcode" \
        --initrd="$initrd" \
        --initrd="$signature_initrd" \
        --cmdline="$(command_line "$root_hash_file" "$@")" \
        --os-release="@$root/usr/lib/os-release" \
        --uname="$kver" \
        --stub="$efi_dir/$(uki_stub_file)" \
        --pcr-private-key="$PCR_KEY" \
        --pcr-public-key="$pcr_public_key" \
        --pcr-banks=sha256 \
        --secureboot-private-key="$BOOT_KEY" \
        --secureboot-certificate="$BOOT_CERT" \
        --output="$output"
}

main "$@"
