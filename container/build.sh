#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

version=${MYOS_VERSION:-$(date -u +%Y.%m.%d).01}
epoch=${SOURCE_DATE_EPOCH:-$(date -u +%s)}

generate_keys() {
    mkdir -p keys
    chmod 700 keys
    if [ ! -f keys/boot.key ]; then
        openssl req -newkey rsa:4096 -keyout keys/boot.key -x509 -sha384 -days 1825 -nodes \
            -subj "/CN=myos Boot/O=myos/" \
            -addext "extendedKeyUsage=1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.10.3.6" \
            -out keys/boot.crt
        openssl x509 -in keys/boot.crt -outform DER -out keys/boot.der
    fi
    if [ ! -f keys/data.key ]; then
        head -c 32 /dev/urandom > keys/data.key
    fi
    chmod 600 keys/*.key
}

podman_build() {
    local target=$1
    shift
    podman build \
        --security-opt label=disable \
        --build-arg "VERSION=$version" \
        --build-arg "SOURCE_DATE_EPOCH=$epoch" \
        --build-arg "CONTAINERS=${CONTAINERS:-yes}" \
        --build-arg "FIRMWARE=${FIRMWARE:-no}" \
        --build-arg "EXTRA_CMDLINE=${EXTRA_CMDLINE:-}" \
        --secret id=data.key,src=keys/data.key \
        --secret id=boot.key,src=keys/boot.key \
        --secret id=boot.crt,src=keys/boot.crt \
        --target "$target" "$@" .
}

case "${1:-}" in
    keys) generate_keys ;;
    rootfs)
        generate_keys
        podman_build rootfs -t myos-rootfs
        ;;
    initrd)
        generate_keys
        podman_build initrd -t myos-initrd
        ;;
    image)
        generate_keys
        podman_build artifacts --output "type=local,dest=out"
        ;;
    *)
        echo "usage: $0 keys|rootfs|initrd|image" >&2
        exit 2
        ;;
esac
