#!/usr/bin/env bash
# Seals a root directory: read-only erofs image plus its dm-verity hash tree and root hash.
# File labels come from the root's SELinux policy, so the image needs no labelled filesystem to build.
#
# Usage: seal-root.sh <root> <output-dir>
# Environment: VERSION, SOURCE_DATE_EPOCH, BUILD_MODE (release: smallest image; dev: fast to build)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"

readonly VERSION=${VERSION:?set VERSION}
readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:?set SOURCE_DATE_EPOCH}
readonly FILE_CONTEXTS=usr/share/factory/etc/selinux/targeted/contexts/files/file_contexts

build_erofs() {
    local root=$1 output=$2
    mkfs.erofs "$(erofs_compression)" \
        -T"$SOURCE_DATE_EPOCH" \
        -U "$(uuidgen --sha1 --namespace @dns --name "$IMAGE_NAME-$VERSION")" \
        --file-contexts="$root/$FILE_CONTEXTS" \
        "$output" "$root"
}

build_verity() {
    local data=$1 hash_tree=$2 root_hash_file=$3
    veritysetup format --salt="$(printf '%s-%s' "$IMAGE_NAME" "$VERSION" | sha256sum | cut -c1-64)" \
        "$data" "$hash_tree" | tee "$(dirname "$hash_tree")/verity.log"
    awk '/^Root hash:/ { print $3 }' "$(dirname "$hash_tree")/verity.log" > "$root_hash_file"
}

main() {
    local root=$1 output_dir=$2
    mkdir -p "$output_dir"
    build_erofs "$root" "$output_dir/root.erofs"
    build_verity "$output_dir/root.erofs" "$output_dir/root.verity" "$output_dir/root.hash"
}

main "$@"
