#!/usr/bin/env bash
# assemble-disk-image copies the root partitions of mkosi's disk into one root image without changing a
# byte or a PARTUUID, drops only the unused tail of the hash partition, rewrites the disk as ESP plus an
# images partition holding that image as root's file, and refuses a root the UKI does not boot. The source
# disk is a small one made here; nothing needs root.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ASSEMBLE=$PWD/scripts/assemble-disk-image.sh
VERSION=2026.12.01.01
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
ROOT_UUID=6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6
HASH_UUID=17559b23-b535-7e9c-5c69-f168344ab9a9
ESP_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765
SECTOR=512
export IMAGE_VERSION=$VERSION IMAGE_ID=myosi ARCHITECTURE=x86-64

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# fill <file> <sector> <sectors>: recognisable bytes that are never zero.
fill() {
    head --bytes=$(($3 * SECTOR)) /dev/zero | tr '\0' "$4" \
        | dd of="$1" bs=$SECTOR seek="$2" conv=notrunc status=none
}

# source_disk <directory>: what mkosi leaves, with a hash partition of 2048 sectors of which 24 are used.
source_disk() {
    local disk=$1/myosi_${VERSION}_x86-64.raw
    mkdir -p "$1"
    truncate --size=16M "$disk"
    sfdisk --quiet "$disk" > /dev/null << TABLE
label: gpt
start=2048, size=4096, type=$ESP_TYPE, uuid=5a3f1b2c-0000-4000-8000-abcdef012345, name="esp"
start=6144, size=16, type=4f68bce3-e8cd-4db1-96e7-fbcaf984b709, name="root-$VERSION-verity-sig"
start=8192, size=2048, type=2c7357ed-ebd2-46d9-aec1-23d437ec2bf5, uuid=$HASH_UUID, name="root-$VERSION-verity"
start=10240, size=4096, type=4f68bce3-e8cd-4db1-96e7-fbcaf984b709, uuid=$ROOT_UUID, name="root-$VERSION"
TABLE
    fill "$disk" 2048 4096 E
    fill "$disk" 6144 16 S
    fill "$disk" 8192 24 H
    fill "$disk" 10240 4096 R
    echo "linux quiet roothash=$ROOT_HASH rw" > "$1/myosi_${VERSION}_x86-64.efi"
}

# slice <file> <start sector> <sectors>
slice() {
    dd if="$1" bs=$SECTOR skip="$2" count="$3" status=none
}

# field <file> <partition name> <column>
field() {
    partx --raw --noheadings --output NAME,"$3" "$1" | while read -r name value; do
        [ "$name" != "$2" ] || echo "$value"
    done
}

assert_refused() {
    local expected=$1 output
    shift
    if output=$(env "$@" "$ASSEMBLE" 2>&1); then
        fail "expected a refusal containing '$expected'"
    fi
    [[ $output == *"$expected"* ]] || fail "expected '$expected', got: $output"
}

out=$WORK/plain
source_disk "$out"
cp "$out/myosi_${VERSION}_x86-64.raw" "$WORK/source.raw"
OUTPUTDIR=$out "$ASSEMBLE" > /dev/null
image=$out/myosi_${VERSION}_x86-64.root.raw
disk=$out/myosi_${VERSION}_x86-64.raw

[ "$(field "$image" "root-$VERSION" UUID)" = "$ROOT_UUID" ] || fail "the root partition lost its PARTUUID"
[ "$(field "$image" "root-$VERSION-verity" UUID)" = "$HASH_UUID" ] || fail "the hash partition lost its PARTUUID"
[ "$(field "$image" "root-$VERSION" SECTORS)" = 4096 ] || fail "the root partition changed size"
[ "$(field "$image" "root-$VERSION-verity" SECTORS)" = 24 ] || fail "the hash partition kept its unused tail, or lost data"
[ "$(field "$image" "root-$VERSION-verity-sig" SECTORS)" = 16 ] || fail "the signature partition changed size"
for part in "root-$VERSION:10240" "root-$VERSION-verity:8192" "root-$VERSION-verity-sig:6144"; do
    name=${part%%:*}
    sectors=$(field "$image" "$name" SECTORS)
    cmp --silent <(slice "$image" "$(field "$image" "$name" START)" "$sectors") <(slice "$WORK/source.raw" "${part##*:}" "$sectors") \
        || fail "the bytes of $name changed"
done
[ "$(stat --format=%a "$image")" = 444 ] || fail "the root image is writable"

[ "$(partx --raw --noheadings --output NAME "$disk" | tr '\n' ' ')" = "esp images " ] || fail "the disk is not ESP plus images"
[ "$(field "$disk" esp UUID)" = 5a3f1b2c-0000-4000-8000-abcdef012345 ] || fail "the ESP lost its PARTUUID"
[ "$(partx --raw --noheadings --output NAME,TYPE "$disk" | grep '^images ' | cut -d' ' -f2)" = "$IMAGES_TYPE" ] || fail "the images partition has the wrong type"
cmp --silent <(slice "$disk" "$(field "$disk" esp START)" 4096) <(slice "$WORK/source.raw" 2048 4096) || fail "the bytes of the ESP changed"
slice "$disk" "$(field "$disk" images START)" "$(field "$disk" images SECTORS)" > "$WORK/images.raw"
listing=$(debugfs -R "ls -l /" "$WORK/images.raw" 2> /dev/null)
read -r _ mode _ owner group _ <<< "$(grep "myosi_${VERSION}_x86-64.root.raw" <<< "$listing")"
[ "$mode $owner $group" = "100444 0 0" ] || fail "the root image in the file system is not root's read-only file: $mode $owner $group"
debugfs -R "dump /myosi_${VERSION}_x86-64.root.raw $WORK/stored.raw" "$WORK/images.raw" 2> /dev/null
cmp --silent "$WORK/stored.raw" "$image" || fail "the stored root image differs from the released one"

before=$(sha256sum "$disk" "$image")
output=$(OUTPUTDIR=$out "$ASSEMBLE")
[[ $output == *"nothing to do"* ]] || fail "a second run did not recognise its own output: $output"
[ "$(sha256sum "$disk" "$image")" = "$before" ] || fail "a second run changed the artifacts"

out=$WORK/compressed
source_disk "$out"
zstd --quiet --rm "$out/myosi_${VERSION}_x86-64.raw"
OUTPUTDIR=$out "$ASSEMBLE" > /dev/null
[ ! -e "$out/myosi_${VERSION}_x86-64.raw" ] || fail "a compressed disk was left uncompressed"
zstd --quiet --decompress "$out/myosi_${VERSION}_x86-64.raw.zst" -o "$WORK/decompressed.raw"
[ "$(partx --raw --noheadings --output NAME "$WORK/decompressed.raw" | tr '\n' ' ')" = "esp images " ] || fail "the compressed disk is not ESP plus images"
[ -z "$(find "$out" -name 'assemble.*')" ] || fail "the work directory was left behind"

out=$WORK/other-root
source_disk "$out"
echo "linux roothash=${ROOT_HASH//6/7} rw" > "$out/myosi_${VERSION}_x86-64.efi"
assert_refused "is not the one" OUTPUTDIR="$out"
[ ! -e "$out/myosi_${VERSION}_x86-64.root.raw" ] || fail "a root image was written for a UKI that does not boot it"
rm "$out/myosi_${VERSION}_x86-64.efi"
assert_refused "no UKI" OUTPUTDIR="$out"
assert_refused "run mkosi first" OUTPUTDIR="$WORK/empty"
echo "assemble-disk-image: ok"
