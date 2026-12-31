#!/usr/bin/env bash
# root-attach picks the root image by the PARTUUID the root hash stands for, never by file name, takes the
# images partition from the disk the boot loader was loaded from, refuses to guess between two, and leaves
# the disk as a link. Real image files are read with the real partx; lsblk, udevadm, e2fsck, mount, losetup
# and setfattr are replaced because they need root and block devices.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ATTACH=$PWD/mkosi.images/initrd/mkosi.extra/usr/libexec/myosi/root-attach
IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
ROOT_UUID=6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6
OTHER_UUID=11111111-2222-4333-8444-555555555555
ESP_UUID=5a3f1b2c-0000-4000-8000-abcdef012345
mkdir -p "$WORK/bin" "$WORK/images" "$WORK/run"

cat > "$WORK/bin/lsblk" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_LSBLK_FAILS:-}" ] || exit 1
device=${*: -1}
if [[ " $* " == *" PKNAME "* ]]; then
    echo "${device%[0-9]}"
    exit 0
fi
while read -r path type; do
    [[ $device != /dev/* ]] || [[ $path == "$device"* ]] || continue
    echo "$path $type"
done < "$STUB_PARTITIONS"
STUB
cat > "$WORK/bin/udevadm" << 'STUB'
#!/usr/bin/env bash
[ "$1" != wait ] || [ -z "${STUB_ESP_ABSENT:-}" ]
STUB
cat > "$WORK/bin/readlink" << 'STUB'
#!/usr/bin/env bash
case ${*: -1} in /dev/disk/by-partuuid/*) echo "$STUB_ESP" ;; *) exec /usr/bin/readlink "$@" ;; esac
STUB
cat > "$WORK/bin/e2fsck" << 'STUB'
#!/usr/bin/env bash
exit "${STUB_FSCK_STATUS:-0}"
STUB
cat > "$WORK/bin/mountpoint" << 'STUB'
#!/usr/bin/env bash
exit 1
STUB
cat > "$WORK/bin/mount" << 'STUB'
#!/usr/bin/env bash
echo "mount $*" >> "$STUB_CALLS"
STUB
cat > "$WORK/bin/setfattr" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$WORK/bin/losetup" << 'STUB'
#!/usr/bin/env bash
echo "losetup $*" >> "$STUB_CALLS"
if [[ " $* " == *" --associated "* ]]; then echo "${STUB_ATTACHED:-}"; else echo /dev/loop7; fi
STUB
cat > "$WORK/bin/sleep" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$WORK"/bin/*

# image <file name> <partuuid of its root partition>
image() {
    truncate --size=4M "$WORK/images/$1"
    printf 'label: gpt\nstart=2048, size=2048, uuid=%s, name="root"\nstart=4096, size=2048, name="hash"\n' "$2" \
        | sfdisk --quiet "$WORK/images/$1" > /dev/null
}

partitions() {
    printf '%s\n' "$@" > "$WORK/partitions"
}

printf '\x06\x00\x00\x00' > "$WORK/variable"
printf '%s' "${ESP_UUID^^}" | iconv -f UTF-8 -t UTF-16LE >> "$WORK/variable"
echo "quiet roothash=$ROOT_HASH rw" > "$WORK/cmdline"
export PATH=$WORK/bin:$PATH COMMAND_LINE_FILE=$WORK/cmdline LOADER_PARTITION_VARIABLE=$WORK/variable \
    IMAGES_MOUNT=$WORK/images BOOT_DISK_LINK=$WORK/run/boot-disk DEVICE_TIMEOUT=2 \
    STUB_PARTITIONS=$WORK/partitions STUB_CALLS=$WORK/calls STUB_ESP=/dev/sda1

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_refused() {
    local expected=$1 output
    shift
    if output=$(env "$@" "$ATTACH" 2>&1); then
        fail "expected a refusal containing '$expected'"
    fi
    [[ $output == *"$expected"* ]] || fail "expected '$expected', got: $output"
}

# The names are swapped on purpose: the newer-looking file is not the one this UKI boots.
image myosi_2026.12.20.01_x86-64.root.raw "$OTHER_UUID"
image myosi_2026.12.01.01_x86-64.root.raw "${ROOT_UUID^^}"
echo "not an image" > "$WORK/images/myosi_2026.12.25.01_x86-64.root.raw"
partitions "/dev/sda1 c12a7328-f81f-11d2-ba4b-00a0c93ec93b" "/dev/sda2 ${IMAGES_TYPE^^}" "/dev/sdb2 $IMAGES_TYPE"

: > "$WORK/calls"
output=$("$ATTACH")
[[ $output == *"disk=/dev/sda images=/dev/sda2 image=myosi_2026.12.01.01_x86-64.root.raw device=/dev/loop7"* ]] || fail "wrong choice: $output"
[ "$(readlink "$WORK/run/boot-disk")" = /dev/sda ] || fail "the boot disk link is wrong"
grep -q "^mount -t ext4 -o rw,noatime,nodev,nosuid,noexec /dev/sda2 $WORK/images\$" "$WORK/calls" || fail "the images partition was not mounted"
grep -q -- "--read-only --partscan $WORK/images/myosi_2026.12.01.01_x86-64.root.raw\$" "$WORK/calls" || fail "the image was not attached read-only with its partitions"

: > "$WORK/calls"
output=$(STUB_ATTACHED=/dev/loop3 "$ATTACH")
[[ $output == *"device=/dev/loop3"* ]] || fail "an attached image was not reused: $output"
! grep -q -- "--find" "$WORK/calls" || fail "an attached image was attached again"

assert_refused "did not appear" STUB_ESP_ABSENT=1
assert_refused "is damaged" STUB_FSCK_STATUS=4
STUB_FSCK_STATUS=1 "$ATTACH" > /dev/null
assert_refused "cannot find the disk of /dev/sda1" STUB_LSBLK_FAILS=1
assert_refused "cannot list the partitions" STUB_LSBLK_FAILS=1 LOADER_PARTITION_VARIABLE="$WORK/absent"

# Without the loader's report the images partition must be the only one attached.
assert_refused "several images partitions" LOADER_PARTITION_VARIABLE="$WORK/absent"
partitions "/dev/sdb1 c12a7328-f81f-11d2-ba4b-00a0c93ec93b" "/dev/sdb2 $IMAGES_TYPE"
output=$(LOADER_PARTITION_VARIABLE="$WORK/absent" "$ATTACH")
[[ $output == *"disk=/dev/sdb images=/dev/sdb2"* ]] || fail "the only images partition was not used: $output"
assert_refused "no images partition on /dev/sda"

partitions "/dev/sda2 $IMAGES_TYPE"
rm "$WORK/images/myosi_2026.12.01.01_x86-64.root.raw"
assert_refused "choose another entry in the boot menu"
echo "quiet rw" > "$WORK/cmdline"
assert_refused "no root hash"
echo "root-attach: ok"
