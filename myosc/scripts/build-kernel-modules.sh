#!/usr/bin/env bash
# Builds the out-of-tree kernel modules selected by PACKAGE_LISTS, for the kernel the root will install.
# A module is selected when config/kernel-modules/<name>.sh exists and <name> is in PACKAGE_LISTS.
# See config/kernel-modules/README.md for how to add one.
#
# Usage: build-kernel-modules.sh <recipes-dir> <output-dir>
# Environment: PACKAGE_LISTS
# Output: <output-dir>/rpms/*.rpm and <output-dir>/sign-file (the kernel's module signing tool)

set -euo pipefail

readonly PACKAGE_LISTS=${PACKAGE_LISTS:-}
readonly WORKDIR=/var/tmp/kernel-modules

selected_recipes() {
    local recipes=$1 recipe
    for recipe in "$recipes"/*.sh; do
        [[ " $PACKAGE_LISTS " == *" $(basename "$recipe" .sh) "* ]] && echo "$recipe"
    done
    return 0
}

newest_kernel_version() {
    dnf5 --assumeyes repoquery --latest-limit=1 --queryformat '%{version}-%{release}.%{arch}\n' kernel-core | head -1
}

install_toolchain() {
    local kernel_version=$1
    dnf5 --assumeyes --setopt=install_weak_deps=False install \
        "kernel-devel-$kernel_version" gcc gcc-c++ make "${@:2}"
}

build_recipe() {
    local recipe=$1 kernel_version=$2 rpm_output=$3
    (
        BUILD_PACKAGES=()
        # shellcheck source=/dev/null
        source "$recipe"
        install_toolchain "$kernel_version" "${BUILD_PACKAGES[@]}"
        build_module "$kernel_version" "$WORKDIR/$(basename "$recipe" .sh)" "$rpm_output"
    )
}

main() {
    local recipes=$1 output=$2 kernel_version recipe
    local -a selected
    mkdir -p "$output/rpms"
    mapfile -t selected < <(selected_recipes "$recipes")
    if [ "${#selected[@]}" -eq 0 ]; then
        echo "No kernel module recipe selected"
        return
    fi

    kernel_version=$(newest_kernel_version)
    for recipe in "${selected[@]}"; do
        echo "Building $(basename "$recipe" .sh) for kernel $kernel_version"
        build_recipe "$recipe" "$kernel_version" "$output/rpms"
    done
    cp "/usr/src/kernels/$kernel_version/scripts/sign-file" "$output/sign-file"
    [ -n "$(ls "$output/rpms")" ]
}

main "$@"
