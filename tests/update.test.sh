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
chmod +x "$workdir/libexec/esp-check"
export MYOSI_ALLOW_NON_ROOT=1
export MYOSI_SYSUPDATE_BIN=$workdir/sysupdate
export MYOSI_SYSUPDATE_DIR=$REPO/mkosi.extra/usr/lib/sysupdate.d

fail() {
    echo "update: $*" >&2
    exit 1
}

# Records its arguments and, when given --definitions=, the sources named there.
cat > "$MYOSI_SYSUPDATE_BIN" <<RECORDER
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$workdir/arguments"
for argument in "\$@"; do
    case \$argument in --definitions=*) grep -h '^Path=https' "\${argument#--definitions=}"/*.transfer | sort -u > "$workdir/sources" ;; esac
done
RECORDER
chmod +x "$MYOSI_SYSUPDATE_BIN"

reset_state() {
    rm -f "$workdir/arguments" "$workdir/sources"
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
test_an_unproven_esp_stops_the_update
test_a_version_is_passed_on
test_a_tag_rewrites_every_source
test_bad_input_never_reaches_sysupdate
echo "update: ok"
