#!/usr/bin/env bash
# Tests that the ESP is only accepted when it is the partition the boot loader names, that identifier is
# unique among the attached disks, and it is on the disk holding the root image the system runs from.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
CHECK=$PWD/mkosi.extra/usr/libexec/myosi/esp-check
ESP_UUID=5a3f1b2c-0000-4000-8000-abcdef012345
mkdir -p "$WORK/bin"

cat > "$WORK/bin/lsblk" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_LSBLK_FAILS:-}" ] || exit 1
if [[ " $* " == *" --inverse "* ]]; then
    [ -z "${STUB_NO_ROOT_DEVICE:-}" ] || exit 32
    # The verity device, then what it is mapped from: the data and the hash partition of the image.
    printf '%s\n' "/dev/mapper/root crypt" "${STUB_ROOT_PARENT:-/dev/loop0}p1 part" "${STUB_ROOT_PARENT:-/dev/loop0} ${STUB_ROOT_PARENT_TYPE:-loop}"
elif [[ " $* " == *" PKNAME "* ]]; then
    device=${*: -1}
    # Without --nodeps, lsblk lists the device mapped on top of a partition before the partition.
    [[ " $* " == *" --nodeps "* ]] || echo "$device"
    echo "${device%[0-9]}"
else
    cat "$STUB_PARTITIONS"
fi
STUB
cat > "$WORK/bin/losetup" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_LOSETUP_FAILS:-}" ] || exit 1
echo "  ${STUB_BACKING:-8:2}  "
STUB
cat > "$WORK/bin/mountpoint" << 'STUB'
#!/usr/bin/env bash
[ -n "${STUB_EFI_SOURCE:-}" ]
STUB
cat > "$WORK/bin/findmnt" << 'STUB'
#!/usr/bin/env bash
if [[ " $* " == *" --mountpoint "* ]]; then
    [ -n "${STUB_IMAGES_SOURCE:-}" ] || exit 1
    echo "$STUB_IMAGES_SOURCE ${STUB_IMAGES_NUMBER:-8:2}"
else
    echo "$STUB_EFI_SOURCE"
fi
STUB
cat > "$WORK/bin/realpath" << 'STUB'
#!/usr/bin/env bash
echo "${*: -1}"
STUB
chmod +x "$WORK"/bin/*

printf '\x06\x00\x00\x00' > "$WORK/variable"
printf '%s' "${ESP_UUID^^}" | iconv -f UTF-8 -t UTF-16LE >> "$WORK/variable"
export PATH=$WORK/bin:$PATH LOADER_PARTITION_VARIABLE=$WORK/variable STUB_PARTITIONS=$WORK/partitions STUB_IMAGES_SOURCE=/dev/sda2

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

partitions "/dev/sda" "/dev/sda1 $ESP_UUID" "/dev/sda2 22222222-0000-4000-8000-000000000000" "/dev/sdb1 11111111-0000-4000-8000-000000000000"
STUB_EFI_SOURCE=/dev/sda1 "$CHECK"

assert_refused "/efi is not mounted" STUB_EFI_SOURCE=
assert_refused "did not report" STUB_EFI_SOURCE=/dev/sda1 LOADER_PARTITION_VARIABLE="$WORK/absent"
assert_refused "is not the partition this system booted from" STUB_EFI_SOURCE=/dev/sdb1
assert_refused "cannot list the partitions" STUB_EFI_SOURCE=/dev/sda1 STUB_LSBLK_FAILS=1

assert_refused "cannot find the devices under the running root" STUB_EFI_SOURCE=/dev/sda1 STUB_NO_ROOT_DEVICE=1
assert_refused "the running root is not a root image" STUB_EFI_SOURCE=/dev/sda1 STUB_ROOT_PARENT=/dev/sdc STUB_ROOT_PARENT_TYPE=disk
assert_refused "cannot find the file behind /dev/loop0" STUB_EFI_SOURCE=/dev/sda1 STUB_LOSETUP_FAILS=1
assert_refused "the images partition is not mounted" STUB_EFI_SOURCE=/dev/sda1 STUB_IMAGES_SOURCE=
assert_refused "is not on the images partition" STUB_EFI_SOURCE=/dev/sda1 STUB_BACKING=0:42
assert_refused "is not on the disk of the running root image" STUB_EFI_SOURCE=/dev/sda1 STUB_IMAGES_SOURCE=/dev/sdb2

partitions "/dev/sda1 $ESP_UUID" "/dev/sdb1 $ESP_UUID"
assert_refused "detach the cloned disk" STUB_EFI_SOURCE=/dev/sda1
partitions "/dev/sda2 22222222-0000-4000-8000-000000000000"
assert_refused "is not attached" STUB_EFI_SOURCE=/dev/sda1
echo "esp-check: ok"
