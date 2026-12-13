#!/usr/bin/env bash
# Copies the kernel modules listed in a file, and the modules they depend on, into the initrd.
# Modules built into the kernel need no copy and are skipped.
#
# Usage: copy-initrd-modules.sh <initrd-root> <kernel-root> <module-list>

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"
# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"

module_files_with_dependencies() {
    local kernel_root=$1 kver=$2 module
    while read -r module; do
        modprobe --set-version="$kver" --dirname="$kernel_root" --show-depends "$module" 2>/dev/null || true
    done | awk '$1 == "insmod" { print $2 }' | sort -u
}

main() {
    local initrd_root=$1 kernel_root=$2 module_list=$3
    local kver modules_dir file
    kver=$(installed_kernel_version "$kernel_root")
    modules_dir="$kernel_root/lib/modules/$kver"

    while read -r file; do
        install -D -m 0644 "$file" "$initrd_root/usr/lib/modules/$kver/${file#"$modules_dir/"}"
    done < <(list_entries "$module_list" | module_files_with_dependencies "$kernel_root" "$kver")

    cp "$modules_dir"/modules.{builtin,builtin.modinfo,order} "$initrd_root/usr/lib/modules/$kver/"
    depmod --basedir="$initrd_root" "$kver"
}

main "$@"
