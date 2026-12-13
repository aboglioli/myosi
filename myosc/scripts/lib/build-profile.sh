# What each build mode trades. release spends time for the smallest artifacts; dev builds fast.
# Source it; do not execute it. Reads BUILD_MODE (release or dev, default release).

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

BUILD_MODE=${BUILD_MODE:-release}

build_profile_value() {
    local release_value=$1 dev_value=$2
    case $BUILD_MODE in
        release) echo "$release_value" ;;
        dev) echo "$dev_value" ;;
        *) die "Unknown BUILD_MODE '$BUILD_MODE' (release or dev)" ;;
    esac
}

erofs_compression() {
    local level
    level=$(build_profile_value 19 1) || return 1
    echo "-zzstd,level=$level"
}

initrd_zstd_level() {
    build_profile_value 19 3
}
