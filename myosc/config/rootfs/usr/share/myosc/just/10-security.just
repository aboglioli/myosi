[group('security')]
secure-boot:
    @bootctl status --no-pager 2>/dev/null | grep -E "Secure Boot|Setup Mode|TPM2|Measured UKI|Boot into FW" || true
    @mokutil --sb-state 2>/dev/null || true

[group('security')]
verity:
    @veritysetup status root 2>/dev/null || veritysetup status usr 2>/dev/null || echo "no verity device active"
    @echo "signature required: $(cat /sys/module/dm_verity/parameters/require_signatures 2>/dev/null || echo unknown)"

[group('security')]
security-check: _root
    #!/usr/bin/env bash
    set -uo pipefail
    status=0
    ok() { printf 'ok    %s\n' "$*"; }
    bad() { printf 'FAIL  %s\n' "$*" >&2; status=1; }
    [ "$(cat /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | tail -c1 | od -An -tu1 | tr -d ' ')" = 1 ] && ok "secure boot enabled" || bad "secure boot is off"
    [ "$(cat /sys/module/dm_verity/parameters/require_signatures 2>/dev/null)" = Y ] && ok "verity signatures required" || bad "verity signatures not required"
    [ "$(getenforce)" = Enforcing ] && ok "selinux enforcing" || bad "selinux not enforcing"
    grep -q lockdown=integrity /proc/cmdline && ok "kernel lockdown" || bad "kernel lockdown missing"
    if cryptsetup luksOpen --test-passphrase --key-file /usr/share/myosc/keys/data.key /dev/disk/by-partlabel/data >/dev/null 2>&1; then
        bad "the bootstrap key still unlocks the data partition: run 'myosc data-seal'"
    else
        ok "bootstrap key no longer unlocks the data partition"
    fi
    [ "$(passwd -S root | cut -d' ' -f2)" = L ] && ok "root is locked" || bad "root has a password: lock it with 'passwd -l root'"
    exit $status

[group('security')]
data-seal: _root
    #!/usr/bin/env bash
    set -euo pipefail
    device=/dev/disk/by-partlabel/data
    systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs= --tpm2-public-key-pcrs=11 --unlock-key-file=/usr/share/myosc/keys/data.key "$device"
    systemd-cryptenroll --recovery-key --unlock-key-file=/usr/share/myosc/keys/data.key "$device"
    cryptsetup luksKillSlot --key-file /usr/share/myosc/keys/data.key "$device" 0
    echo "The disk now unlocks through the TPM and the recovery key printed above. Store that key safely."

[group('security')]
enroll-keys:
    @bootctl status --no-pager | grep -i "secure boot"
    @echo "Boot certificate: /efi/keys/boot.der. Put the firmware in Setup Mode to enroll it automatically at the next boot."
