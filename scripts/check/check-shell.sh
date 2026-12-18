#!/usr/bin/env bash
# Lints every shell script of the repository with shellcheck, from a pinned
# container image, so every machine and CI report the same findings.
#
# Scripts are selected by shebang, not by extension: everything that runs on
# a host is extensionless. A sourced library has no shebang and declares its
# shell with a `# shellcheck shell=` line; one that has neither would be
# skipped without notice, so that is refused.
#
# Usage: check-shell.sh    (from the repository root; needs podman)
# Environment: SHELLCHECK_IMAGE

set -euo pipefail

readonly SHELLCHECK_IMAGE=${SHELLCHECK_IMAGE:-docker.io/koalaman/shellcheck:v0.12.0}
readonly SEVERITY=warning

find_scripts() {
    grep -rlE '^#!.*\b(ba)?sh\b|^# shellcheck shell=' \
        --exclude-dir=.git --exclude-dir=build --exclude-dir=.worktrees --exclude-dir=mkosi.cache . | sort
}

require_libraries_declare_their_shell() {
    local scripts=$1 library
    for library in ./mkosi.shared/*.sh; do
        if ! grep -qxF "$library" <<< "$scripts"; then
            echo "check: $library has no shebang and no '# shellcheck shell=' line, so it would not be linted" >&2
            return 1
        fi
    done
}

main() {
    local scripts
    local -a files
    scripts=$(find_scripts)
    [ -n "$scripts" ] || { echo "check: the shebang scan matched no scripts" >&2; exit 1; }
    require_libraries_declare_their_shell "$scripts"
    mapfile -t files <<< "$scripts"
    printf 'linting %d scripts\n' "${#files[@]}"
    podman run --rm --security-opt label=disable --volume "$PWD:/repo:ro" --workdir /repo \
        "$SHELLCHECK_IMAGE" -S "$SEVERITY" "${files[@]}"
}

main "$@"
