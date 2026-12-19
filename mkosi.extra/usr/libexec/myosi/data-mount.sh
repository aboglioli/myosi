# shellcheck shell=bash
# Source beside a shipped command. Btrfs can report the primary device by kernel name after a pool
# reboot. Accept an alias only if it resolves to the same device node, never by label or UUID alone.
# Usage: is_mapping_source <findmnt-source> <expected-node>; is_data_mount <mountpoint>

# The opened data volume. The initrd creates the mapping under this name.
readonly DATA_VOLUME=/dev/mapper/data

is_mapping_source() {
    local node=${1%%\[*} expected=$2
    [[ $node == "$expected" || $node -ef $expected ]]
}

is_data_mount() {
    local target=$1 record
    record=$(findmnt -rn -M "$target" -o SOURCE,FSTYPE) || return 1
    [[ $record == *"[$target] btrfs" ]] || return 1
    is_mapping_source "${record% btrfs}" "$DATA_VOLUME"
}
