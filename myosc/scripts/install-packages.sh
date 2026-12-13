#!/usr/bin/env bash
# Installs the packages named in the given list files into a root directory with dnf5.
#
# Usage: install-packages.sh <root> <package-list>...
# Environment: FEDORA_RELEASE, LOCAL_RPMS (optional directory of extra .rpm files to install too)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

readonly FEDORA_RELEASE=${FEDORA_RELEASE:?set FEDORA_RELEASE}
readonly LOCAL_RPMS=${LOCAL_RPMS:-}
readonly DNF_CACHE=/var/cache/libdnf5
readonly UNUSED_KERNEL_INSTALL_HOOKS=(20-grub.install 50-dracut.install 51-dracut-rescue.install)

mask_unused_kernel_install_hooks() {
    local root=$1 hook
    mkdir -p "$root/etc/kernel/install.d"
    for hook in "${UNUSED_KERNEL_INSTALL_HOOKS[@]}"; do
        ln -sf /dev/null "$root/etc/kernel/install.d/$hook"
    done
}

install_packages() {
    local root=$1
    shift
    dnf5 --assumeyes --installroot="$root" --releasever="$FEDORA_RELEASE" --use-host-config \
        --setopt=install_weak_deps=False --setopt=tsflags=nodocs \
        --setopt=cachedir="$DNF_CACHE" --setopt=keepcache=1 \
        install --allowerasing "$@"
}

remove_package_manager_state() {
    local root=$1
    rm -rf "$root"/var/cache/* "$root"/var/lib/dnf "$root"/var/log/*
}

local_rpm_files() {
    [ -n "$LOCAL_RPMS" ] && find "$LOCAL_RPMS" -name '*.rpm' | sort
    return 0
}

main() {
    local root=$1
    shift
    local packages
    mapfile -t packages < <(list_entries "$@"; local_rpm_files)

    echo "Installing ${#packages[@]} packages into $root"
    mask_unused_kernel_install_hooks "$root"
    install_packages "$root" "${packages[@]}"
    remove_package_manager_state "$root"
}

main "$@"
