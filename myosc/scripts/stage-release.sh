#!/usr/bin/env bash
# Turns the build artifacts into the files `myosc update` downloads: the root, verity tree and verity
# signature as compressed partition images named with the partition UUID that sysupdate writes into the
# partition table, the signed UKI, and the SHA256SUMS manifest that sysupdate verifies them against.
#
# Usage: stage-release.sh <artifacts-dir> <release-dir> <version>

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"

compress() {
    zstd --quiet --force -19 --threads=0 -o "$2" "$1"
}

main() {
    local artifacts=$1 release=$2 version=$3 root_hash root_uuid verity_uuid
    root_hash=$(tr -d '\n' < "$artifacts/root.hash")
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    mkdir -p "$release"
    compress "$artifacts/root.erofs" "$release/$(artifact_name "$version" "_${root_uuid}.root.raw.zst")"
    compress "$artifacts/root.verity" "$release/$(artifact_name "$version" "_${verity_uuid}.verity.raw.zst")"
    compress "$artifacts/root.verity-sig" "$release/$(artifact_name "$version" .verity-sig.raw.zst)"
    cp "$artifacts/$(artifact_name "$version" .efi)" "$release/"
    cp "$artifacts/boot.der" "$release/"

    (cd "$release" && sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS)
}

main "$@"
