# Features: a directory under config/features holds everything one capability adds to the image.
#
#   packages.txt       packages to install
#   packages.verify    packages that must (or, with a leading !, must not) be installed afterwards
#   rootfs/            files copied onto the root
#   kernel-module.sh   recipe for an out-of-tree kernel module
#   cmdline.txt        kernel arguments
#
# Every file is optional. `base` is always part of the image. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

FEATURES_DIR=${FEATURES_DIR:-/config/features}

# selected_features <feature>...: base first, then the given features, each once, each checked to exist.
selected_features() {
    local feature
    echo base
    for feature in "$@"; do
        [ "$feature" = base ] && continue
        [ -d "$FEATURES_DIR/$feature" ] || die "Unknown feature '$feature' (see $FEATURES_DIR)" || return 1
        echo "$feature"
    done | awk '!seen[$0]++'
}

# feature_files <name> <feature>...: the paths of <name> that the selected features provide.
feature_files() {
    local name=$1 feature path
    shift
    while read -r feature; do
        path=$FEATURES_DIR/$feature/$name
        [ -e "$path" ] && echo "$path"
    done < <(selected_features "$@")
    return 0
}
