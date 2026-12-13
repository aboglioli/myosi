# Reads configuration lists: one entry per whitespace-separated word, text after # ignored.
# Source it; do not execute it.

# Prints the entries of the given files, one per line, in order, without duplicates.
list_entries() {
    sed -e 's/#.*//' "$@" | tr -s ' \t\n' '\n' | sed '/^$/d' | awk '!seen[$0]++'
}
