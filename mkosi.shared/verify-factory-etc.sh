#!/usr/bin/env bash
# Fails when the factory /etc of an image about to be sealed holds what must
# not ship to every host: a backup copy or lock left by the account tools, a
# private key or SSH host key generated at build time, or a machine-id.
# Every host would share them, and the image is public.
#
# Usage: verify-factory-etc.sh <factory-etc-directory>

set -euo pipefail

readonly INSTALL_LEFTOVERS=(passwd- shadow- group- gshadow- subuid- subgid- .pwd.lock brlapi.key)

problems=0

report() {
    echo "verify-factory-etc: $*" >&2
    problems=$((problems + 1))
}

check_install_leftovers() {
    local factory=$1 name
    for name in "${INSTALL_LEFTOVERS[@]}"; do
        [ ! -e "$factory/$name" ] || report "$name was left by the installation"
    done
}

check_no_generated_secrets() {
    local factory=$1 file found
    found=$(grep --recursive --binary-files=without-match --files-with-matches "PRIVATE KEY" "$factory" 2>/dev/null || true)
    while IFS= read -r file; do
        [ -z "$file" ] || report "${file#"$factory/"} holds a private key generated at build time"
    done <<< "$found"
    found=$(find "$factory/ssh" -name 'ssh_host_*' 2>/dev/null || true)
    while IFS= read -r file; do
        [ -z "$file" ] || report "${file#"$factory/"} is a host key generated at build time"
    done <<< "$found"
}

check_machine_id_is_unset() {
    local factory=$1 id
    [ -e "$factory/machine-id" ] || return 0
    id=$(cat "$factory/machine-id")
    [ "$id" = uninitialized ] || [ -z "$id" ] || report "machine-id is set: hosts would share an identity"
}

main() {
    local factory=${1:?usage: verify-factory-etc.sh <factory-etc-directory>}
    [ -d "$factory" ] || { echo "verify-factory-etc: $factory is not a directory" >&2; exit 1; }
    check_install_leftovers "$factory"
    check_no_generated_secrets "$factory"
    check_machine_id_is_unset "$factory"
    [ "$problems" -eq 0 ]
}

main "$@"
