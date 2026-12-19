#!/usr/bin/env bash
# security-check reports an unsealed data volume and a wrong boot partition
# as failures and exits non-zero for them. The checks it delegates are
# replaced by switches; the tools that read accounts and keyrings answer as
# on a finalized host.

set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
export MYOSI_ALLOW_NON_ROOT=1

fail() {
    echo "security-check: $*" >&2
    exit 1
}

install_commands() {
    local name
    mkdir "$workdir/libexec" "$workdir/bin"
    cp "$REPO"/mkosi.extra/usr/libexec/myosi/{lib.sh,security-check} "$workdir/libexec/"
    printf '#!/usr/bin/env bash\nif [ "${STUB_UNSEALED:-}" = 1 ]; then echo "myosi: the bootstrap key still opens the volume" >&2; exit 1; fi\nif [ -n "${STUB_UNSEALED:-}" ]; then echo "myosi: $STUB_UNSEALED" >&2; exit 1; fi\necho "Bootstrap retired"\n' > "$workdir/libexec/data-seal"
    printf '#!/usr/bin/env bash\nif [ -n "${STUB_WRONG_ESP:-}" ]; then echo "myosi: /efi is not mounted" >&2; exit 1; fi\n' > "$workdir/libexec/esp-check"
    printf '#!/usr/bin/env bash\necho "nothing to prune"\n' > "$workdir/libexec/etc-prune"
    printf '#!/usr/bin/env bash\necho "root L 2026-01-01 0 99999 7 -1"\n' > "$workdir/bin/passwd"
    for name in homectl nvidia-ctk; do printf '#!/usr/bin/env bash\nexit 1\n' > "$workdir/bin/$name"; done
    for name in authselect keyctl mountpoint; do printf '#!/usr/bin/env bash\nexit 0\n' > "$workdir/bin/$name"; done
    chmod +x "$workdir"/libexec/* "$workdir"/bin/*
    PATH=$workdir/bin:$PATH
}

test_a_sealed_volume_and_the_booted_esp_are_reported_ok() {
    local output
    output=$("$workdir/libexec/security-check" 2>&1) || true
    [[ $output == *'ok    Bootstrap retired'* ]] || fail "the sealed volume is not reported: $output"
    [[ $output == *'ok    /efi is the partition this system booted from'* ]] || fail "the boot partition is not reported: $output"
}

test_an_unsealed_volume_fails() {
    local output
    if output=$(STUB_UNSEALED=1 "$workdir/libexec/security-check" 2>&1); then fail "passed with an unsealed volume"; fi
    [[ $output == *'FAIL  the bootstrap key still opens the volume'* ]] || fail "the unsealed volume is not named: $output"
    [[ $output == *'myosi data-seal'* ]] || fail "an unsealed volume is not pointed at data-seal: $output"
}

test_a_missing_recovery_key_is_not_sent_to_data_seal() {
    local output
    if output=$(STUB_UNSEALED='has no recovery key; add one with: systemd-cryptenroll --recovery-key /dev/x' "$workdir/libexec/security-check" 2>&1); then fail "passed without a recovery key"; fi
    [[ $output == *'FAIL  has no recovery key'* ]] || fail "the missing recovery key is not named: $output"
    if [[ $output == *'myosi data-seal'* ]]; then fail "pointed at data-seal, which cannot add a recovery key to a sealed volume"; fi
}

test_a_wrong_boot_partition_fails() {
    local output
    if output=$(STUB_WRONG_ESP=1 "$workdir/libexec/security-check" 2>&1); then fail "passed with a wrong boot partition"; fi
    [[ $output == *'FAIL  /efi is not mounted'* ]] || fail "the boot partition problem is not named: $output"
}

install_commands
test_a_sealed_volume_and_the_booted_esp_are_reported_ok
test_an_unsealed_volume_fails
test_a_missing_recovery_key_is_not_sent_to_data_seal
test_a_wrong_boot_partition_fails
echo "security-check: ok"
