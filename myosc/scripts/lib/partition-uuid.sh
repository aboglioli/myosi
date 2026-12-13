# Discoverable Partitions: the root and verity partitions take their UUIDs from the root hash, so the
# kernel command line alone names both. Source it; do not execute it.

uuid_from_hex() {
    local hex=$1
    echo "${hex:0:8}-${hex:8:4}-${hex:12:4}-${hex:16:4}-${hex:20:12}"
}

root_partition_uuid() {
    uuid_from_hex "${1:0:32}"
}

verity_partition_uuid() {
    uuid_from_hex "${1:32:32}"
}
