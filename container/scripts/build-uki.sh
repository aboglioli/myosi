#!/usr/bin/env bash
# Builds the signed unified kernel image: kernel, initrd and a command line that pins the verity root hash.
#
# The image also carries a signed TPM policy for the kernel, so a TPM-sealed disk key keeps unlocking
# after every update that is signed with the same key.
#
# Usage: build-uki.sh <root> <initrd> <microcode> <root-hash-file> <root-signature> <cmdline-file> <output>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt),
#              PCR_KEY (default: /run/secrets/pcr.key), EXTRA_CMDLINE (optional, appended last)

set -euo pipefail

readonly BOOT_KEY=${BOOT_KEY:-/run/secrets/boot.key}
readonly BOOT_CERT=${BOOT_CERT:-/run/secrets/boot.crt}
readonly PCR_KEY=${PCR_KEY:-/run/secrets/pcr.key}
readonly EXTRA_CMDLINE=${EXTRA_CMDLINE:-}

command_line() {
    local cmdline_file=$1 root_hash_file=$2
    printf '%s roothash=%s %s' \
        "$(grep -v '^#' "$cmdline_file" | tr '\n' ' ')" "$(cat "$root_hash_file")" "$EXTRA_CMDLINE"
}

build_signature_initrd() {
    local signature=$1 workdir
    workdir=$(mktemp -d)
    install -m 0444 "$signature" "$workdir/root.hash.p7s"
    (cd "$workdir" && echo root.hash.p7s | cpio --create --format=newc --reproducible --quiet) > "$workdir.cpio"
    echo "$workdir.cpio"
}

main() {
    local root=$1 initrd=$2 microcode=$3 root_hash_file=$4 root_signature=$5 cmdline_file=$6 output=$7
    local kver efi_dir pcr_public_key signature_initrd
    kver=$("$(dirname "$0")/print-kernel-version.sh" "$root")
    efi_dir=$root/usr/lib/systemd/boot/efi
    pcr_public_key=$(mktemp)
    openssl pkey -in "$PCR_KEY" -pubout -out "$pcr_public_key"

    signature_initrd=$(build_signature_initrd "$root_signature")

    mkdir -p "$(dirname "$output")"
    ukify build \
        --linux="$root/usr/lib/modules/$kver/vmlinuz" \
        --microcode="$microcode" \
        --initrd="$initrd" \
        --initrd="$signature_initrd" \
        --cmdline="$(command_line "$cmdline_file" "$root_hash_file")" \
        --os-release="@$root/usr/lib/os-release" \
        --uname="$kver" \
        --stub="$efi_dir/linuxx64.efi.stub" \
        --pcr-private-key="$PCR_KEY" \
        --pcr-public-key="$pcr_public_key" \
        --pcr-banks=sha256 \
        --secureboot-private-key="$BOOT_KEY" \
        --secureboot-certificate="$BOOT_CERT" \
        --output="$output"
}

main "$@"
