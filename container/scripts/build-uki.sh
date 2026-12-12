#!/usr/bin/env bash
# Builds the signed unified kernel image: kernel, initrd and a command line that pins the verity root hash.
#
# Usage: build-uki.sh <root> <initrd> <root-hash-file> <cmdline-file> <output>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt),
#              EXTRA_CMDLINE (optional, appended last)

set -euo pipefail

readonly BOOT_KEY=${BOOT_KEY:-/run/secrets/boot.key}
readonly BOOT_CERT=${BOOT_CERT:-/run/secrets/boot.crt}
readonly EXTRA_CMDLINE=${EXTRA_CMDLINE:-}

command_line() {
    local cmdline_file=$1 root_hash_file=$2
    printf '%s roothash=%s %s' \
        "$(grep -v '^#' "$cmdline_file" | tr '\n' ' ')" "$(cat "$root_hash_file")" "$EXTRA_CMDLINE"
}

main() {
    local root=$1 initrd=$2 root_hash_file=$3 cmdline_file=$4 output=$5
    local kver efi_dir
    kver=$("$(dirname "$0")/print-kernel-version.sh" "$root")
    efi_dir=$root/usr/lib/systemd/boot/efi

    mkdir -p "$(dirname "$output")"
    ukify build \
        --linux="$root/usr/lib/modules/$kver/vmlinuz" \
        --initrd="$initrd" \
        --cmdline="$(command_line "$cmdline_file" "$root_hash_file")" \
        --os-release="@$root/usr/lib/os-release" \
        --uname="$kver" \
        --stub="$efi_dir/linuxx64.efi.stub" \
        --secureboot-private-key="$BOOT_KEY" \
        --secureboot-certificate="$BOOT_CERT" \
        --output="$output"
}

main "$@"
