#!/usr/bin/env bash
# Turns the disk image mkosi builds into what a host uses.
#
# mkosi writes one disk with four partitions: the ESP, the erofs root, its
# dm-verity hash tree and the signature of the root hash. A host keeps every
# root as a file on one images partition instead, so this makes:
#
#   <id>_<version>_<arch>.root.raw   the root image: the three root partitions,
#                                    byte for byte and with their PARTUUIDs,
#                                    behind a partition table of their own.
#                                    sysupdate downloads this file.
#   <id>_<version>_<arch>.raw[.zst]  the installable disk, replacing mkosi's:
#                                    the same ESP and an images partition
#                                    holding that one root image. systemd-repart
#                                    grows it and adds the data volume on first
#                                    boot.
#
# The partitions are copied, never rebuilt: the root hash in the signed UKI
# covers these exact bytes, and the initrd finds the root image by the
# PARTUUID that hash stands for.
#
# MUST run after `mkosi build`, which writes the UKI last. Running it again
# on its own output changes nothing.
#
# Usage: IMAGE_VERSION=<calver> [OUTPUTDIR=build] scripts/assemble-disk-image.sh
# Environment: IMAGE_ID (default myosi), ARCHITECTURE (default: this machine)

set -euo pipefail
shopt -s inherit_errexit

readonly ID=${IMAGE_ID:-myosi}
readonly VER=${IMAGE_VERSION:?IMAGE_VERSION is required}
readonly OUT=${OUTPUTDIR:-build}
ARCH=${ARCHITECTURE:-$(uname -m | sed -e 's/^x86_64$/x86-64/' -e 's/^aarch64$/arm64/')}
readonly ARCH

readonly ESP_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
# Keep in step with mkosi.extra/usr/lib/repart.d/10-images.conf and root-attach.
readonly IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765
readonly SECTOR=512
readonly ALIGNMENT=2048
# Room for the journal and the tables of the images file system.
readonly FILE_SYSTEM_OVERHEAD=$((192 * 1024 * 1024))

readonly DISK=$OUT/${ID}_${VER}_${ARCH}.raw
readonly ROOT_IMAGE=$OUT/${ID}_${VER}_${ARCH}.root.raw
readonly UKI=$OUT/${ID}_${VER}_${ARCH}.efi

die() {
    echo "assemble-disk-image: ERROR: $*" >&2
    exit 1
}

# partition_field <disk> <label or type> <column>: one column of the single
# partition with that name or type; empty when there is none.
partition_field() {
    local disk=$1 wanted=$2 column=$3 table number start sectors type uuid name
    local -a found=()
    table=$(partx --raw --noheadings --output NR,START,SECTORS,TYPE,UUID,NAME "$disk") || die "cannot read the partition table of $disk"
    while read -r number start sectors type uuid name; do
        [ -n "$number" ] || continue
        if [ "$name" = "$wanted" ] || [ "${type,,}" = "$wanted" ]; then
            case $column in
                start) found+=("$start") ;;
                sectors) found+=("$sectors") ;;
                type) found+=("${type,,}") ;;
                uuid) found+=("${uuid,,}") ;;
            esac
        fi
    done <<< "$table"
    [ "${#found[@]}" -le 1 ] || die "$disk has several partitions called $wanted"
    echo "${found[0]:-}"
}

# copy_partition <disk> <label or type> <destination> <destination sector> [sectors]
copy_partition() {
    local disk=$1 wanted=$2 destination=$3 at=$4 start sectors
    start=$(partition_field "$disk" "$wanted" start)
    [ -n "$start" ] || die "$disk has no partition $wanted"
    sectors=${5:-$(partition_field "$disk" "$wanted" sectors)}
    dd if="$disk" of="$destination" bs=1M conv=notrunc,sparse status=none \
        iflag=skip_bytes,count_bytes oflag=seek_bytes \
        skip=$((start * SECTOR)) count=$((sectors * SECTOR)) seek=$((at * SECTOR))
}

# used_sectors <disk> <label>: the length of a partition without its
# zero-filled tail, in whole 4K blocks. mkosi gives the hash tree a fixed
# partition far larger than the tree, and a download should not carry the
# rest. A block of a hash tree is never all zero, so nothing of it is cut.
used_sectors() {
    local disk=$1 start low=0 high middle
    start=$(partition_field "$disk" "$2" start)
    high=$(($(partition_field "$disk" "$2" sectors) * SECTOR / 4096))
    while [ "$low" -lt "$high" ]; do
        middle=$(((low + high) / 2))
        if cmp --silent --bytes=$(((high - middle) * 4096)) \
            --ignore-initial=$((start * SECTOR + middle * 4096)):0 "$disk" /dev/zero; then
            high=$middle
        else
            low=$((middle + 1))
        fi
    done
    echo $((low * 4096 / SECTOR))
}

aligned() {
    echo $((($1 + ALIGNMENT - 1) / ALIGNMENT * ALIGNMENT))
}

# assert_uki_names_root <source disk>: the initrd looks for the PARTUUIDs
# the root hash on the kernel command line stands for, its first and its
# last 128 bits. An image whose partitions carry other ones never boots.
assert_uki_names_root() {
    local source=$1 found hash compact
    [ -f "$UKI" ] || die "no UKI at $UKI"
    found=$(LC_ALL=C grep --text --only-matching --extended-regexp 'roothash=[a-f0-9]{64}' "$UKI" | sort --unique) \
        || die "$UKI names no root hash"
    [ "$(wc --lines <<< "$found")" -eq 1 ] || die "$UKI names several root hashes"
    hash=${found#roothash=}
    compact=$(partition_field "$source" "root-$VER" uuid)
    [ "${compact//-/}" = "${hash:0:32}" ] || die "the root partition is not the one $UKI boots (root hash $hash)"
    compact=$(partition_field "$source" "root-$VER-verity" uuid)
    [ "${compact//-/}" = "${hash:32:32}" ] || die "the hash partition is not the one $UKI boots (root hash $hash)"
}

# write_table <file> <sectors> <sfdisk lines>: a new file of that size with
# that partition table. The table is written while the file is empty; what
# is copied in afterwards never crosses it.
write_table() {
    rm -f "$1"
    truncate --size=$(($2 * SECTOR)) "$1"
    sfdisk --quiet "$1" <<< $'label: gpt\nunit: sectors\n'"$3" > /dev/null
}

# write_root_image <source disk>: the three root partitions in a file of their own.
write_root_image() {
    local source=$1 name at=$ALIGNMENT sectors table=''
    local -a copies=()
    for name in "root-$VER" "root-$VER-verity" "root-$VER-verity-sig"; do
        sectors=$(partition_field "$source" "$name" sectors)
        [ -n "$sectors" ] || die "$source has no partition $name"
        [ "$name" != "root-$VER-verity" ] || sectors=$(used_sectors "$source" "$name")
        [ "$sectors" -gt 0 ] || die "the partition $name of $source is empty"
        table+="start=$at, size=$sectors, type=$(partition_field "$source" "$name" type), uuid=$(partition_field "$source" "$name" uuid), name=\"$name\""$'\n'
        copies+=("$name $at $sectors")
        at=$(aligned $((at + sectors)))
    done
    # The backup partition table takes the last 33 sectors.
    write_table "$ROOT_IMAGE" $((at + ALIGNMENT)) "$table"
    for name in "${copies[@]}"; do
        read -r name at sectors <<< "$name"
        copy_partition "$source" "$name" "$ROOT_IMAGE" "$at" "$sectors"
    done
    chmod 0444 "$ROOT_IMAGE"
}

# write_disk <source disk> <destination> <work directory>
write_disk() {
    local source=$1 destination=$2 work=$3 esp_sectors images_bytes images_sectors images_at name
    esp_sectors=$(partition_field "$source" "$ESP_TYPE" sectors)
    [ -n "$esp_sectors" ] || die "$source has no EFI system partition"

    mkdir "$work/images"
    cp --reflink=auto --sparse=always "$ROOT_IMAGE" "$work/images/"
    images_bytes=$(($(stat --format=%s "$ROOT_IMAGE") + FILE_SYSTEM_OVERHEAD))
    images_sectors=$(aligned $(((images_bytes + SECTOR - 1) / SECTOR)))
    # largefile: a few large files, so almost no inode tables.
    mkfs.ext4 -q -F -L images -m 0 -T largefile -d "$work/images" \
        "$work/images.raw" "$((images_sectors * SECTOR / 1024))k"
    # mkfs records whoever ran this as the owner. On a host that user id
    # belongs to somebody, and only root may replace a root image.
    name=$(basename "$ROOT_IMAGE")
    debugfs -w -R "set_inode_field /$name uid 0" "$work/images.raw" 2> /dev/null
    debugfs -w -R "set_inode_field /$name gid 0" "$work/images.raw" 2> /dev/null

    images_at=$(aligned $((ALIGNMENT + esp_sectors)))
    write_table "$destination" $((images_at + images_sectors + ALIGNMENT)) \
        "start=$ALIGNMENT, size=$esp_sectors, type=$ESP_TYPE, uuid=$(partition_field "$source" "$ESP_TYPE" uuid), name=\"esp\"
start=$images_at, size=$images_sectors, type=$IMAGES_TYPE, name=\"images\""
    copy_partition "$source" "$ESP_TYPE" "$destination" "$ALIGNMENT"
    dd if="$work/images.raw" of="$destination" bs=1M conv=notrunc,sparse status=none \
        oflag=seek_bytes seek=$((images_at * SECTOR))
}

main() {
    local work source compressed=false
    if [ -f "$DISK.zst" ]; then
        compressed=true
    elif [ ! -f "$DISK" ]; then
        die "no disk image at $DISK or $DISK.zst; run mkosi first"
    fi

    work=$(mktemp --directory --tmpdir="$OUT" assemble.XXXXXX)
    # shellcheck disable=SC2064 # the directory is known now and must not change
    trap "rm -rf -- '$work'" EXIT

    source=$DISK
    if [ "$compressed" = true ]; then
        source=$work/source.raw
        zstd --quiet --decompress --sparse "$DISK.zst" -o "$source"
    fi

    if [ -n "$(partition_field "$source" "$IMAGES_TYPE" start)" ]; then
        echo "assemble-disk-image: $(basename "$DISK") already holds an images partition; nothing to do"
        return 0
    fi

    assert_uki_names_root "$source"
    write_root_image "$source"
    write_disk "$source" "$work/disk.raw" "$work"

    if [ "$compressed" = true ]; then
        zstd --quiet --force -T0 "$work/disk.raw" -o "$work/disk.raw.zst"
        mv -f "$work/disk.raw.zst" "$DISK.zst"
    else
        mv -f "$work/disk.raw" "$DISK"
    fi
    echo "assemble-disk-image: root image $(basename "$ROOT_IMAGE") ($(($(stat --format=%s "$ROOT_IMAGE") / 1024 / 1024)) MiB)"
    echo "assemble-disk-image: installable disk $(basename "$DISK") rewritten: ESP and an images partition holding it"
}

main
