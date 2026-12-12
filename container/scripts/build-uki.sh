#!/usr/bin/env bash
# Builds the signed unified kernel image: kernel, initrd and a command line that pins the verity root hash.
#
# The image also carries a signed TPM policy for the kernel, so a TPM-sealed disk key keeps unlocking
# after every update that is signed with the same key.
#
# Usage: build-uki.sh <root> <initrd> <microcode> <root-hash-file> <cmdline-file> <output>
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

main() {
    local root=$1 initrd=$2 microcode=$3 root_hash_file=$4 cmdline_file=$5 output=$6
    local kver efi_dir pcr_public_key
    kver=$("$(dirname "$0")/print-kernel-version.sh" "$root")
    efi_dir=$root/usr/lib/systemd/boot/efi
    pcr_public_key=$(mktemp)
    openssl pkey -in "$PCR_KEY" -pubout -out "$pcr_public_key"

    mkdir -p "$(dirname "$output")"
    ukify build \
        --linux="$root/usr/lib/modules/$kver/vmlinuz" \
        --microcode="$microcode" \
        --initrd="$initrd" \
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
