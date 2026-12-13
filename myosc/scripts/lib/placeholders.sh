# Fills {{NAME}} placeholders in the text files of a directory tree with the value of the variable NAME.
# Source it; do not execute it.

# render_placeholders <directory> <NAME>...
render_placeholders() {
    local directory=$1 name file
    shift
    for name in "$@"; do
        while IFS= read -r file; do
            sed -i "s|{{$name}}|${!name}|g" "$file"
        done < <(grep -rIl --fixed-strings "{{$name}}" "$directory" || true)
    done
}
