# Locations of the signing material and the check that it is present.
# The build mounts the keys as secrets; override the variables to sign with files elsewhere.
# Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

readonly BOOT_KEY=${BOOT_KEY:-/run/secrets/boot.key}
readonly BOOT_CERT=${BOOT_CERT:-/run/secrets/boot.crt}
readonly PCR_KEY=${PCR_KEY:-/run/secrets/pcr.key}

require_signing_files() {
    local file
    for file in "$@"; do
        [ -r "$file" ] || die "Missing signing file: $file"
    done
}
