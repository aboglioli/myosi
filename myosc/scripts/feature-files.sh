#!/usr/bin/env bash
# Prints the paths of one kind of file that the selected features provide, one per line.
#
# Usage: feature-files.sh <name> [feature]...
#   feature-files.sh packages.txt nvidia desktop
# Environment: FEATURES_DIR (default /config/features)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/features.sh
source "$LIB_DIR/features.sh"

feature_files "$@"
