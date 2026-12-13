#!/usr/bin/env bash
# Builds myosc with podman. Artifacts are written to out/.
#
# Usage: build.sh <command>
#   keys     create the boot signing key, the TPM policy key and the bootstrap data key if missing
#   rootfs        build the root into the local image <name>-rootfs (the root is at /rootfs)
#   kernel-modules, initrd, sealed-root
#                 likewise: build up to that stage into the local image <name>-<stage>
#   image         build everything and write the artifacts to out/
#
# Environment (all optional):
#   MYOSC_VERSION        image version, default: today's date plus .01
#   SOURCE_DATE_EPOCH   timestamp baked into the artifacts, default: time of the last commit
#   PACKAGE_LISTS       package lists from config/packages to install, default: DEFAULT_PACKAGE_LISTS in config/image.conf
#   BUILD_MODE          release (default): best compression; dev: fast to build, larger artifacts
#   EXTRA_CMDLINE       kernel arguments appended to the UKI command line, e.g. "console=ttyS0"

set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh

readonly KEYS_DIR=keys
readonly OUTPUT_DIR=out
readonly VERSION=${MYOSC_VERSION:-$(date -u +%Y.%m.%d).01}
readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || date -u +%s)}
readonly PACKAGE_LISTS=${PACKAGE_LISTS:-$DEFAULT_PACKAGE_LISTS}
readonly EXTRA_CMDLINE=${EXTRA_CMDLINE:-}
readonly BUILD_MODE=${BUILD_MODE:-release}

usage() {
    sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
}

create_boot_key() {
    [ -f "$KEYS_DIR/boot.key" ] && return
    openssl req -newkey rsa:4096 -keyout "$KEYS_DIR/boot.key" -out "$KEYS_DIR/boot.crt" \
        -x509 -sha384 -days 1825 -nodes -subj "/CN=$IMAGE_NAME Boot/O=$IMAGE_NAME/" \
        -addext "extendedKeyUsage=1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.10.3.6"
}

create_data_key() {
    [ -f "$KEYS_DIR/data.key" ] && return
    head -c 32 /dev/urandom > "$KEYS_DIR/data.key"
}

create_pcr_key() {
    [ -f "$KEYS_DIR/pcr.key" ] && return
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$KEYS_DIR/pcr.key"
}

create_keys() {
    mkdir -p "$KEYS_DIR"
    chmod 700 "$KEYS_DIR"
    create_boot_key
    create_pcr_key
    create_data_key
    chmod 600 "$KEYS_DIR"/*.key
}

podman_build() {
    local target=$1
    shift
    podman build \
        --security-opt label=disable \
        --build-arg "FEDORA_RELEASE=$FEDORA_RELEASE" \
        --build-arg "VERSION=$VERSION" \
        --build-arg "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH" \
        --build-arg "PACKAGE_LISTS=$PACKAGE_LISTS" \
        --build-arg "EXTRA_CMDLINE=$EXTRA_CMDLINE" \
        --build-arg "BUILD_MODE=$BUILD_MODE" \
        --secret "id=data.key,src=$KEYS_DIR/data.key" \
        --secret "id=boot.key,src=$KEYS_DIR/boot.key" \
        --secret "id=boot.crt,src=$KEYS_DIR/boot.crt" \
        --secret "id=pcr.key,src=$KEYS_DIR/pcr.key" \
        --target "$target" "$@" .
}

main() {
    local command=${1:-}
    case $command in
        keys) create_keys ;;
        rootfs | kernel-modules | initrd | sealed-root)
            create_keys
            podman_build "$command" --tag "$IMAGE_NAME-$command"
            ;;
        image)
            create_keys
            podman_build artifacts --output "type=local,dest=$OUTPUT_DIR"
            ;;
        *) usage ;;
    esac
}

main "$@"
