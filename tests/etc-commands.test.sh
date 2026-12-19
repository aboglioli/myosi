#!/usr/bin/env bash
# etc-list, etc-diff, etc-reset and etc-prune against a factory tree and an
# upper layer in a temporary directory. A reset only queues; the initrd's
# apply-etc-reset is what removes, and it is run here as the next boot would.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly LIBEXEC=$REPO/mkosi.extra/usr/libexec/myosi
readonly APPLY=$REPO/mkosi.images/initrd/mkosi.extra/usr/libexec/myosi/apply-etc-reset

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
export MYOSI_ETC_LAYERS=$workdir/layers
export MYOSI_ETC_FACTORY=$workdir/factory
export MYOSI_ETC=$workdir/etc
export MYOSI_ALLOW_NON_ROOT=1
readonly UPPER=$MYOSI_ETC_LAYERS/etc
readonly QUEUE=$MYOSI_ETC_LAYERS/reset.queue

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

test_list_names_the_state_of_every_entry() {
    local output
    build_trees
    output=$("$LIBEXEC/etc-list" 2>/dev/null)
    [ "$output" = "$(printf '%-8s %s\n' changed changed.conf same link deleted removed.conf \
        same same.conf deleted stale-whiteout local sub/local.conf)" ] || fail "unexpected list: $output"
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

test_reset_queues_and_the_next_boot_removes() {
    build_trees
    "$LIBEXEC/etc-reset" /etc/changed.conf sub /etc/not-changed.conf >/dev/null
    "$LIBEXEC/etc-reset" changed.conf >/dev/null
    [ "$("$LIBEXEC/etc-reset" --list)" = changed.conf$'\n'sub ] || fail "unexpected queue: $(cat "$QUEUE")"
    [ -e "$UPPER/changed.conf" ] && [ -d "$UPPER/sub" ] || fail "queueing edited the upper layer"
    "$APPLY" >/dev/null
    [ ! -e "$UPPER/changed.conf" ] && [ ! -e "$UPPER/sub" ] || fail "a queued path is still overridden"
    [ -e "$UPPER/same.conf" ] || fail "a path that was not queued was removed"
    [ ! -e "$QUEUE" ] || fail "the queue was not consumed"
}

test_reset_cancel_drops_the_queue() {
    build_trees
    "$LIBEXEC/etc-reset" changed.conf >/dev/null
    "$LIBEXEC/etc-reset" --cancel >/dev/null
    "$APPLY" >/dev/null
    [ -e "$UPPER/changed.conf" ] || fail "a cancelled reset was applied"
}

test_reset_refuses_a_path_outside_the_layer() {
    local bad
    build_trees
    echo keep > "$workdir/outside"
    for bad in ../../outside /etc/../outside sub/../../outside / '' --force $'a\nb'; do
        if "$LIBEXEC/etc-reset" "$bad" >/dev/null 2>&1; then fail "queued '$bad'"; fi
    done
    [ ! -e "$QUEUE" ] || fail "a refused path reached the queue"
}

test_the_next_boot_never_leaves_the_upper_layer() {
    build_trees
    mkdir "$workdir/outside-directory"
    echo keep > "$workdir/outside-directory/file"
    ln -s "$workdir/outside-directory" "$UPPER/escape"
    printf 'escape/file\n../outside-directory/file\n%s\n' "$workdir/outside-directory/file" > "$QUEUE"
    "$APPLY" >/dev/null
    [ -e "$workdir/outside-directory/file" ] || fail "a queued path removed a file outside the upper layer"
    echo escape > "$QUEUE"
    "$APPLY" >/dev/null
    [ -e "$workdir/outside-directory/file" ] || fail "removing a symlink followed it"
    [ ! -L "$UPPER/escape" ] || fail "the symlink itself was not reset"
}

test_a_failed_removal_stays_queued_and_never_fails_the_boot() {
    build_trees
    mkdir "$UPPER/locked"
    echo host > "$UPPER/locked/file"
    chmod 500 "$UPPER/locked"
    printf 'locked/file\nchanged.conf\n' > "$QUEUE"
    "$APPLY" >/dev/null 2>&1 || fail "a failed removal failed the boot"
    chmod 700 "$UPPER/locked"
    [ ! -e "$UPPER/changed.conf" ] || fail "a failed removal stopped the other resets"
    [ "$(cat "$QUEUE")" = locked/file ] || fail "the path that could not be removed left the queue"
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
    [ ! -e "$QUEUE" ] || fail "a report queued something"
}

test_prune_apply_queues_only_the_dead_entries() {
    build_trees
    "$LIBEXEC/etc-prune" apply >/dev/null 2>&1
    [ -e "$UPPER/same.conf" ] || fail "pruning edited the upper layer"
    "$APPLY" >/dev/null
    [ ! -e "$UPPER/same.conf" ] && [ ! -L "$UPPER/link" ] && [ ! -e "$UPPER/stale-whiteout" ] || fail "a dead entry is left"
    [ -e "$UPPER/changed.conf" ] && [ -c "$UPPER/removed.conf" ] && [ -e "$UPPER/sub/local.conf" ] || fail "a real override was dropped"
}

test_prune_refuses_an_unknown_action() {
    build_trees
    if "$LIBEXEC/etc-prune" 'apply; true' >/dev/null 2>&1; then fail "accepted an unknown action"; fi
    [ ! -e "$QUEUE" ] || fail "an unknown action queued something"
}

test_list_names_the_state_of_every_entry
test_list_refuses_without_an_upper
test_diff_of_a_changed_file_succeeds_and_shows_both_sides
test_diff_of_a_missing_file_fails
test_reset_queues_and_the_next_boot_removes
test_reset_cancel_drops_the_queue
test_reset_refuses_a_path_outside_the_layer
test_the_next_boot_never_leaves_the_upper_layer
test_a_failed_removal_stays_queued_and_never_fails_the_boot
test_reset_treats_shell_syntax_as_a_name
test_prune_reports_without_changing_anything
test_prune_apply_queues_only_the_dead_entries
test_prune_refuses_an_unknown_action
echo "etc-commands: ok"
