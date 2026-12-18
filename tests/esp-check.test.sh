#!/usr/bin/env bash
# Tests that the ESP is only accepted when it is the partition the boot loader names, that identifier is
# unique among the attached disks, and it is on the disk of the running root.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
CHECK=$PWD/mkosi.extra/usr/libexec/myosi/esp-check
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
ROOT_UUID=6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6
ESP_UUID=5a3f1b2c-0000-4000-8000-abcdef012345
mkdir -p "$WORK/bin"

cat > "$WORK/bin/lsblk" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_LSBLK_FAILS:-}" ] || exit 1
if [[ " $* " == *" PKNAME "* ]]; then
    device=${*: -1}
    # Without --nodeps, lsblk lists the device mapped on top of a partition before the partition.
    [[ " $* " == *" --nodeps "* ]] || echo "$device"
    echo "${device%[0-9]}"
else
    cat "$STUB_PARTITIONS"
fi
STUB
cat > "$WORK/bin/mountpoint" << 'STUB'
#!/usr/bin/env bash
[ -n "${STUB_EFI_SOURCE:-}" ]
STUB
cat > "$WORK/bin/findmnt" << 'STUB'
#!/usr/bin/env bash
echo "$STUB_EFI_SOURCE"
STUB
cat > "$WORK/bin/realpath" << 'STUB'
#!/usr/bin/env bash
echo "${*: -1}"
STUB
chmod +x "$WORK"/bin/*

printf '\x06\x00\x00\x00' > "$WORK/variable"
printf '%s' "${ESP_UUID^^}" | iconv -f UTF-8 -t UTF-16LE >> "$WORK/variable"
echo "quiet roothash=$ROOT_HASH rw" > "$WORK/cmdline"
export PATH=$WORK/bin:$PATH LOADER_PARTITION_VARIABLE=$WORK/variable COMMAND_LINE_FILE=$WORK/cmdline STUB_PARTITIONS=$WORK/partitions

assert_refused() {
    local expected=$1 output
    shift
    if output=$(env "$@" "$CHECK" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

partitions() {
    printf '%s\n' "$@" > "$WORK/partitions"
}

partitions "/dev/sda" "/dev/sda1 $ESP_UUID" "/dev/sda2 ${ROOT_UUID^^}" "/dev/sdb1 11111111-0000-4000-8000-000000000000"
STUB_EFI_SOURCE=/dev/sda1 "$CHECK"

assert_refused "/efi is not mounted" STUB_EFI_SOURCE=
assert_refused "did not report" STUB_EFI_SOURCE=/dev/sda1 LOADER_PARTITION_VARIABLE="$WORK/absent"
assert_refused "is not the partition this system booted from" STUB_EFI_SOURCE=/dev/sdb1
assert_refused "cannot list the partitions" STUB_EFI_SOURCE=/dev/sda1 STUB_LSBLK_FAILS=1

partitions "/dev/sda1 $ESP_UUID" "/dev/sda2 $ROOT_UUID" "/dev/sdb1 $ESP_UUID"
assert_refused "detach the cloned disk" STUB_EFI_SOURCE=/dev/sda1
partitions "/dev/sda1 $ESP_UUID" "/dev/sda2 $ROOT_UUID" "/dev/sdb2 $ROOT_UUID"
assert_refused "detach the cloned disk" STUB_EFI_SOURCE=/dev/sda1
partitions "/dev/sda1 $ESP_UUID" "/dev/sdb2 $ROOT_UUID"
assert_refused "is not on the disk of the running root" STUB_EFI_SOURCE=/dev/sda1
partitions "/dev/sda2 $ROOT_UUID"
assert_refused "is not attached" STUB_EFI_SOURCE=/dev/sda1
partitions "/dev/sda1 $ESP_UUID" "/dev/sda2 $ROOT_UUID"
echo "quiet" > "$WORK/cmdline"
assert_refused "no root hash" STUB_EFI_SOURCE=/dev/sda1
echo "esp-check: ok"
