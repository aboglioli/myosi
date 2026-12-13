#!/usr/bin/env bash
# Turns a freshly installed root into the myosc root: version stamp, service presets, mount points.
# Run after the configuration overlay has been copied over the root.
#
# Usage: configure-rootfs.sh <root>
# Environment: VERSION, FEDORA_RELEASE

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"

readonly VERSION=${VERSION:?set VERSION}
readonly FEDORA_RELEASE=${FEDORA_RELEASE:?set FEDORA_RELEASE}

stamp_image_version() {
    local root=$1
    sed -i "s/@VERSION@/$VERSION/g" "$root/usr/lib/os-release"
    mkdir -p "$root/usr/share/myosc"
    cat > "$root/usr/share/myosc/version" <<VERSION_FILE
IMAGE_NAME=myosc
IMAGE_VERSION=$VERSION
FEDORA_RELEASE=$FEDORA_RELEASE
KERNEL_VERSION=$(installed_kernel_version "$root")
VERSION_FILE
}

reset_machine_identity() {
    local root=$1
    chmod 0000 "$root/etc/shadow" "$root/etc/gshadow"
    echo uninitialized > "$root/etc/machine-id"
}

apply_service_presets() {
    local root=$1
    systemctl --root="$root" preset-all
    systemctl --root="$root" --global preset-all
    systemctl --root="$root" set-default "$(default_target "$root")"
}

default_target() {
    local root=$1
    if [ -e "$root/usr/lib/systemd/system/greetd.service" ]; then
        echo graphical.target
    else
        echo multi-user.target
    fi
}

compile_glib_schemas() {
    local root=$1
    [ -d "$root/usr/share/glib-2.0/schemas" ] || return 0
    glib-compile-schemas "$root/usr/share/glib-2.0/schemas"
}

rebuild_module_index() {
    local root=$1 kver
    kver=$(installed_kernel_version "$root")
    depmod --basedir="$root" "$kver"
    test -s "$root/usr/lib/modules/$kver/vmlinuz"
}

label_factory_etc_like_etc() {
    local root=$1
    echo "/usr/share/factory/etc /etc" >> "$root/etc/selinux/targeted/contexts/files/file_contexts.subs"
}

create_mount_points() {
    local root=$1
    rm -rf "${root:?}"/{root,mnt,srv,home,efi} "${root:?}"/boot/*
    ln -s var/roothome "$root/root"
    ln -s var/mnt "$root/mnt"
    mkdir -p "$root"/{srv,home,efi,boot,.etc}
}

main() {
    local root=$1
    stamp_image_version "$root"
    reset_machine_identity "$root"
    apply_service_presets "$root"
    compile_glib_schemas "$root"
    rebuild_module_index "$root"
    label_factory_etc_like_etc "$root"
    create_mount_points "$root"
}

main "$@"
