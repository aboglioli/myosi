# Copies a configuration overlay onto a root, filling its {{NAME}} placeholders on the way.
# Source it; do not execute it. The values come from the variables of the same names.

# shellcheck source=placeholders.sh
source "$(dirname "${BASH_SOURCE[0]}")/placeholders.sh"

# apply_overlay <overlay> <root> <NAME>...
apply_overlay() {
    local overlay=$1 root=$2 rendered
    shift 2
    rendered=$(mktemp -d)
    cp -a "$overlay/." "$rendered/"
    render_placeholders "$rendered" "$@"
    cp -a "$rendered/." "$root/"
    rm -rf "$rendered"
}
