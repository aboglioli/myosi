#!/usr/bin/env bash
# etc-list, etc-diff, etc-reset and etc-prune against a factory tree and an
# upper layer in a temporary directory.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly LIBEXEC=$REPO/mkosi.extra/usr/libexec/myosi

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
export MYOSI_ETC_LAYERS=$workdir/layers
export MYOSI_ETC_FACTORY=$workdir/factory
export MYOSI_ETC=$workdir/etc
export MYOSI_ALLOW_NON_ROOT=1
readonly UPPER=$MYOSI_ETC_LAYERS/etc

fail() {
    echo "etc-commands: $*" >&2
    exit 1
}

build_trees() {
    rm -rf "${workdir:?}"/{layers,factory,etc}
    mkdir -p "$UPPER/sub" "$MYOSI_ETC_FACTORY/sub" "$MYOSI_ETC"
    echo image > "$MYOSI_ETC_FACTORY/same.conf"
    echo image > "$MYOSI_ETC_FACTORY/changed.conf"
    echo image > "$MYOSI_ETC_FACTORY/removed.conf"
    ln -s /usr/lib/target "$MYOSI_ETC_FACTORY/link"
    echo image > "$UPPER/same.conf"
    echo host > "$UPPER/changed.conf"
    echo host > "$UPPER/sub/local.conf"
    ln -s /usr/lib/target "$UPPER/link"
    # What overlayfs leaves in the upper for a deleted file: a 0:0 character device.
    mknod "$UPPER/removed.conf" c 0 0
    mknod "$UPPER/stale-whiteout" c 0 0
    cp -a "$UPPER/changed.conf" "$MYOSI_ETC/changed.conf"
}

test_list_shows_files_links_and_deletions() {
    local output
    build_trees
    output=$("$LIBEXEC/etc-list" 2>/dev/null | sort)
    [ "$output" = "$(printf '%s\n' \
        'changed  changed.conf' 'changed  link' 'changed  same.conf' 'changed  sub/local.conf' \
        'deleted  removed.conf' 'deleted  stale-whiteout')" ] || fail "unexpected list: $output"
}

test_list_refuses_without_an_upper() {
    build_trees
    rm -rf "$MYOSI_ETC_LAYERS"
    if "$LIBEXEC/etc-list" >/dev/null 2>&1; then fail "listed without an upper layer"; fi
}

test_diff_of_a_changed_file_succeeds_and_shows_both_sides() {
    local output
    build_trees
    output=$("$LIBEXEC/etc-diff" /etc/changed.conf) || fail "differences were reported as a failure"
    [[ $output == *-image* && $output == *+host* ]] || fail "the diff lacks a side: $output"
}

test_diff_of_a_missing_file_fails() {
    build_trees
    if "$LIBEXEC/etc-diff" nowhere.conf >/dev/null 2>&1; then fail "a comparison that could not be made passed"; fi
}

test_reset_removes_one_override() {
    build_trees
    "$LIBEXEC/etc-reset" /etc/changed.conf >/dev/null
    [ ! -e "$UPPER/changed.conf" ] || fail "the override is still there"
    [ -e "$UPPER/same.conf" ] || fail "another override was removed"
}

test_reset_refuses_a_path_outside_the_layer() {
    build_trees
    echo keep > "$workdir/outside"
    if "$LIBEXEC/etc-reset" "../../outside" >/dev/null 2>&1; then fail "accepted a path with .."; fi
    [ -e "$workdir/outside" ] || fail "removed a file outside the upper layer"
}

test_reset_refuses_a_directory() {
    build_trees
    if "$LIBEXEC/etc-reset" sub >/dev/null 2>&1; then fail "removed a directory from the upper layer"; fi
    [ -d "$UPPER/sub" ] || fail "the directory is gone"
}

test_reset_treats_shell_syntax_as_a_name() {
    build_trees
    "$LIBEXEC/etc-reset" "\$(touch $workdir/executed)" >/dev/null
    [ ! -e "$workdir/executed" ] || fail "a path was run as a command"
}

test_prune_reports_without_changing_anything() {
    local output
    build_trees
    output=$("$LIBEXEC/etc-prune" 2>/dev/null)
    [[ $output == *'identical to image   same.conf'* ]] || fail "the identical copy is not reported: $output"
    [[ $output == *'identical to image   link'* ]] || fail "the identical link is not reported: $output"
    [[ $output == *'hides nothing        stale-whiteout'* ]] || fail "the stale deletion is not reported: $output"
    [[ $output != *changed.conf* && $output != *removed.conf* ]] || fail "a real override is reported: $output"
    [ -e "$UPPER/same.conf" ] || fail "a report removed a file"
}

test_prune_apply_drops_only_the_dead_entries() {
    build_trees
    "$LIBEXEC/etc-prune" apply >/dev/null 2>&1
    [ ! -e "$UPPER/same.conf" ] && [ ! -L "$UPPER/link" ] && [ ! -e "$UPPER/stale-whiteout" ] || fail "a dead entry is left"
    [ -e "$UPPER/changed.conf" ] && [ -c "$UPPER/removed.conf" ] && [ -e "$UPPER/sub/local.conf" ] || fail "a real override was dropped"
}

test_prune_refuses_an_unknown_action() {
    build_trees
    if "$LIBEXEC/etc-prune" 'apply; true' >/dev/null 2>&1; then fail "accepted an unknown action"; fi
    [ -e "$UPPER/same.conf" ] || fail "an unknown action changed the layer"
}

test_list_shows_files_links_and_deletions
test_list_refuses_without_an_upper
test_diff_of_a_changed_file_succeeds_and_shows_both_sides
test_diff_of_a_missing_file_fails
test_reset_removes_one_override
test_reset_refuses_a_path_outside_the_layer
test_reset_refuses_a_directory
test_reset_treats_shell_syntax_as_a_name
test_prune_reports_without_changing_anything
test_prune_apply_drops_only_the_dead_entries
test_prune_refuses_an_unknown_action
echo "etc-commands: ok"
