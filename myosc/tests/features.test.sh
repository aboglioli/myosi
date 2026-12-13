#!/usr/bin/env bash
# Tests scripts/lib/features.sh and scripts/lib/entry-list.sh against a throwaway features directory.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

FEATURES_DIR=$(mktemp -d)
trap 'rm -rf "$FEATURES_DIR"' EXIT
mkdir -p "$FEATURES_DIR"/{base,alpha,beta}
printf 'one two # three\nfour\n' > "$FEATURES_DIR/base/packages.txt"
printf 'five\n' > "$FEATURES_DIR/alpha/packages.txt"

# shellcheck source=scripts/lib/features.sh
source scripts/lib/features.sh
# shellcheck source=scripts/lib/entry-list.sh
source scripts/lib/entry-list.sh

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

assert_equal "base alpha" "$(selected_features alpha | tr '\n' ' ' | sed 's/ $//')" "base comes first"
assert_equal "base alpha" "$(selected_features alpha base alpha | tr '\n' ' ' | sed 's/ $//')" "duplicates and base are ignored"
assert_equal "$FEATURES_DIR/base/packages.txt $FEATURES_DIR/alpha/packages.txt" "$(feature_files packages.txt alpha beta | tr '\n' ' ' | sed 's/ $//')" "only existing files are listed"
assert_equal "one two four five" "$(list_entries "$FEATURES_DIR/base/packages.txt" "$FEATURES_DIR/alpha/packages.txt" | tr '\n' ' ' | sed 's/ $//')" "comments are dropped"
assert_equal "" "$(selected_features missing 2>/dev/null || true)" "an unknown feature fails"
echo "features: ok"
