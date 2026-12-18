#!/usr/bin/env bash
# Tests that /efi is generated from the partition the boot loader reports, and from nothing else.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
GENERATOR=mkosi.extra/usr/lib/systemd/system-generators/myosi-esp-mount
mkdir -p "$WORK/out"

# Four attribute bytes, then the UUID as UTF-16LE.
printf '\x06\x00\x00\x00' > "$WORK/variable"
printf '5A3F1B2C-0000-4000-8000-ABCDEF012345' | iconv -f UTF-8 -t UTF-16LE >> "$WORK/variable"

LOADER_PARTITION_VARIABLE="$WORK/variable" "$GENERATOR" "$WORK/out"
grep --quiet '^What=/dev/disk/by-partuuid/5a3f1b2c-0000-4000-8000-abcdef012345$' "$WORK/out/efi.mount" \
    || { echo "FAIL: the mount does not name the reported partition" >&2; exit 1; }
[ -L "$WORK/out/local-fs.target.wants/efi.mount" ] || { echo "FAIL: the mount is not wanted by local-fs.target" >&2; exit 1; }

rm -rf "$WORK/out"
mkdir -p "$WORK/out"
LOADER_PARTITION_VARIABLE="$WORK/absent" "$GENERATOR" "$WORK/out"
[ -z "$(ls -A "$WORK/out")" ] || { echo "FAIL: a mount was generated without a report" >&2; exit 1; }

printf '\x06\x00\x00\x00not-a-uuid' > "$WORK/variable"
LOADER_PARTITION_VARIABLE="$WORK/variable" "$GENERATOR" "$WORK/out"
[ -z "$(ls -A "$WORK/out")" ] || { echo "FAIL: a mount was generated from an invalid identifier" >&2; exit 1; }
echo "esp-mount: ok"
