#!/usr/bin/env bash
# update accepts a version, --tag and --refresh and nothing else, reaches a
# tag through a private copy of the transfer definitions, and writes nothing
# when /efi is not proven to be the booted partition. systemd-sysupdate is
# replaced by a recorder and esp-check by a switch: the real ones need root,
# a release and a booted system.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
readonly UPDATE=$workdir/libexec/update
mkdir "$workdir/libexec"
cp "$REPO"/mkosi.extra/usr/libexec/myosi/{lib.sh,update} "$workdir/libexec/"
printf '#!/usr/bin/env bash\n[ -z "${STUB_ESP_REFUSED:-}" ]\n' > "$workdir/libexec/esp-check"
printf '#!/usr/bin/env bash\nexit 0\n' > "$workdir/libexec/data-seal"
chmod +x "$workdir/libexec/esp-check" "$workdir/libexec/data-seal"
export MYOSI_ALLOW_NON_ROOT=1
export MYOSI_SYSUPDATE_BIN=$workdir/sysupdate
export MYOSI_SYSUPDATE_DIR=$REPO/mkosi.extra/usr/lib/sysupdate.d

fail() {
    echo "update: $*" >&2
    exit 1
}

# Records its calls and, when given --definitions=, the sources named there.
cat > "$MYOSI_SYSUPDATE_BIN" <<RECORDER
#!/usr/bin/env bash
echo "sysupdate \$1" >> "$workdir/calls"
if [ "\$1" = vacuum ]; then [ -z "\${STUB_VACUUM_FAILS:-}" ]; exit; fi
[ -n "\${STUB_NOTHING_NEWER:-}" ] || touch "$workdir/entries/myosi_2026.12.20.01_x86-64+3.efi"
printf '%s\n' "\$@" > "$workdir/arguments"
for argument in "\$@"; do
    case \$argument in --definitions=*) grep -h '^Path=https' "\${argument#--definitions=}"/*.transfer | sort -u > "$workdir/sources" ;; esac
done
RECORDER
chmod +x "$MYOSI_SYSUPDATE_BIN"

mkdir "$workdir/bin"
printf '#!/usr/bin/env bash\necho "bootctl $*" >> "%s/calls"\n' "$workdir" > "$workdir/bin/bootctl"
printf '#!/usr/bin/env bash\necho "systemctl $*" >> "%s/calls"\n' "$workdir" > "$workdir/bin/systemctl"
chmod +x "$workdir/bin/bootctl" "$workdir/bin/systemctl"
PATH=$workdir/bin:$PATH

export ENTRY_DIR=$workdir/entries

reset_state() {
    rm -rf "$workdir/arguments" "$workdir/sources" "$workdir/calls" "$ENTRY_DIR"
    mkdir "$ENTRY_DIR"
    touch "$ENTRY_DIR/myosi_2026.12.01.01_x86-64.efi"
}

test_an_update_that_installed_nothing_keeps_a_pin() {
    reset_state
    STUB_NOTHING_NEWER=1 "$UPDATE" >/dev/null 2>&1
    if grep -q bootctl "$workdir/calls"; then fail "released a pin although nothing was installed"; fi
}

test_a_blessed_image_is_not_a_new_one() {
    reset_state
    touch "$ENTRY_DIR/myosi_2026.12.20.01_x86-64.efi"
    "$UPDATE" >/dev/null 2>&1
    if grep -q bootctl "$workdir/calls"; then fail "a changed boot counter was taken for a new image"; fi
}

test_leftovers_are_cleared_first_and_a_pin_is_released_last() {
    reset_state
    "$UPDATE" >/dev/null 2>&1
    [ "$(cat "$workdir/calls")" = 'sysupdate vacuum'$'\n''sysupdate update'$'\n''bootctl set-default ' ] \
        || fail "unexpected order: $(cat "$workdir/calls")"
}

test_leftovers_that_cannot_be_cleared_only_warn() {
    reset_state
    STUB_VACUUM_FAILS=1 "$UPDATE" >/dev/null 2>"$workdir/stderr" || fail "a failed vacuum stopped the update"
    grep -q 'WARNING: could not clear' "$workdir/stderr" || fail "a failed vacuum was silent"
    [ -e "$workdir/arguments" ] || fail "sysupdate update did not run after a failed vacuum"
}

test_refresh_merges_sysexts_even_when_no_image_arrived() {
    reset_state
    STUB_NOTHING_NEWER=1 "$UPDATE" --refresh >/dev/null 2>&1
    grep -q '^systemctl restart systemd-sysext.service$' "$workdir/calls" || fail "--refresh did not merge after a run without a new image"
    reset_state
    "$UPDATE" >/dev/null 2>&1
    if grep -q systemctl "$workdir/calls"; then fail "merged sysexts without --refresh"; fi
}

test_no_argument_installs_the_newest() {
    reset_state
    "$UPDATE" >/dev/null 2>&1
    [ "$(cat "$workdir/arguments")" = update ] || fail "unexpected arguments: $(cat "$workdir/arguments")"
}

test_a_version_is_passed_on() {
    reset_state
    "$UPDATE" 2026.11.15.01 >/dev/null 2>&1
    [ "$(cat "$workdir/arguments")" = update$'\n'2026.11.15.01 ] || fail "the version was not passed on"
}

test_a_tag_rewrites_every_source() {
    reset_state
    "$UPDATE" --tag 2026.11.15.01 >/dev/null 2>&1
    [ "$(cat "$workdir/sources")" = 'Path=https://github.com/aboglioli/myosi/releases/download/2026.11.15.01/' ] \
        || fail "the definitions still name another source: $(cat "$workdir/sources")"
    grep -q 'releases/latest/download' "$MYOSI_SYSUPDATE_DIR/10-root.transfer" || fail "the shipped definitions were edited"
}

test_bad_input_never_reaches_sysupdate() {
    local -a arguments
    for arguments in "--verify=no" "--definitions=/tmp" "--tag" "--tag latest/../x" "--tag 2026.11.15;id" "a b" "2026.11.15/x"; do
        reset_state
        # shellcheck disable=SC2086 # each case is a list of arguments
        if "$UPDATE" $arguments >/dev/null 2>&1; then fail "accepted: $arguments"; fi
        [ ! -e "$workdir/arguments" ] || fail "sysupdate ran for: $arguments"
    done
}

test_an_unproven_esp_stops_the_update() {
    reset_state
    if STUB_ESP_REFUSED=1 "$UPDATE" >/dev/null 2>&1; then fail "updated without a proven ESP"; fi
    [ ! -e "$workdir/arguments" ] || fail "sysupdate ran without a proven ESP"
}

test_no_argument_installs_the_newest
test_leftovers_are_cleared_first_and_a_pin_is_released_last
test_leftovers_that_cannot_be_cleared_only_warn
test_refresh_merges_sysexts_even_when_no_image_arrived
test_an_update_that_installed_nothing_keeps_a_pin
test_a_blessed_image_is_not_a_new_one
test_an_unproven_esp_stops_the_update
test_a_version_is_passed_on
test_a_tag_rewrites_every_source
test_bad_input_never_reaches_sysupdate
echo "update: ok"
