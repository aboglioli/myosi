#!/usr/bin/env bash
# Moves the installed /etc to /usr/share/factory/etc and leaves /etc empty.
# At boot /etc becomes an overlay: this factory tree below, the host's own changes above.
#
# Usage: snapshot-factory-etc.sh <root>

set -euo pipefail

readonly FACTORY_ETC=usr/share/factory/etc

copy_etc_to_factory() {
    local root=$1
    rm -rf "${root:?}/$FACTORY_ETC"
    mkdir -p "$root/usr/share/factory"
    cp -a "$root/etc" "$root/$FACTORY_ETC"
}

# A relative link such as ../usr/lib/os-release only resolves once the tree is mounted at /etc.
# Rewriting it as an absolute path makes it resolve from the factory tree as well.
make_escaping_symlinks_absolute() {
    local root=$1 link target relative absolute
    while IFS= read -r -d '' link; do
        target=$(readlink "$link")
        [[ $target == /* ]] && continue
        relative=${link#"$root/$FACTORY_ETC/"}
        absolute=$(realpath -m -s "/etc/$(dirname "$relative")/$target")
        [ -e "$root$absolute" ] && ln -sfn "$absolute" "$link"
    done < <(find "$root/$FACTORY_ETC" -xtype l -print0)
}

empty_etc() {
    local root=$1
    find "$root/etc" -mindepth 1 -delete
}

empty_volatile_directories() {
    local root=$1
    rm -rf "${root:?}"/{var,tmp,dev,run,proc,sys}/*
}

main() {
    local root=$1
    copy_etc_to_factory "$root"
    make_escaping_symlinks_absolute "$root"
    empty_etc "$root"
    empty_volatile_directories "$root"
}

main "$@"
