#!/usr/bin/env bash
# Assertions run INSIDE a freshly installed myosi VM, over the vsock SSH
# channel opened by vm-boot-test.sh. Everything here is a property of a
# FIRST boot: repart has just built the pool, tmpfiles has run once, and
# nothing has been carried over from an earlier image. That is the whole
# point — an upgraded host keeps directories and SELinux labels from
# whatever version created them, so it can never tell you whether the
# current tmpfiles.d still produces them.
#
# Exits non-zero if any check fails, after running them all, so one run
# reports every problem rather than the first.

set -uo pipefail

PASS=0; FAIL=0
ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
bad()  { printf '  FAIL  %s\n' "$1"; printf '        %s\n' "$2"; FAIL=$((FAIL+1)); }
check(){ # check <description> <expected> <actual>
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected [$2] got [$3]"; fi
}
# SELinux type only — the user/role prefix differs by who created the
# object and is not what policy enforces on.
setype() { ls -Zd "$1" 2>/dev/null | awk '{print $1}' | cut -d: -f3; }

echo "== identity =="
printf '  image   %s\n' "$(sed -n 's/^IMAGE_VERSION=//p' /usr/share/myosi/version 2>/dev/null)"
printf '  kernel  %s\n' "$(uname -r)"

echo "== SELinux =="
check "enforcing"            "Enforcing" "$(getenforce 2>/dev/null)"
# myosi boots with audit=0, so the kernel drops every denial record before
# it can reach the journal: grepping for "avc: denied" returns 0 whether the
# policy is clean or in ruins, which is the most dangerous kind of green.
# Assert the precondition instead, so this reads as "not checked" rather
# than "checked and fine", and the day audit is turned on the count starts
# meaning something.
if grep -qw 'audit=0' /proc/cmdline; then
    printf '  SKIP  AVC denials not auditable (audit=0 on the kernel cmdline)\n'
else
    AVC=$(journalctl -b --no-pager 2>/dev/null | grep -ci 'avc: *denied')
    check "zero AVC denials"     "0"         "$AVC"
fi

echo "== subvolume roots and the paths whose tmpfiles t-lines were removed =="
# /var /home /srv carry no myosi t-line: systemd's own var.conf (q /var)
# and home.conf (Q /home, q /srv) create and label them. /etc keeps one.
check "/var                  var_t"                "var_t"               "$(setype /var)"
check "/home                 home_root_t"          "home_root_t"         "$(setype /home)"
check "/srv                  var_t"                "var_t"               "$(setype /srv)"
check "/etc                  etc_t"                "etc_t"               "$(setype /etc)"
check "/var/log              var_log_t"            "var_log_t"           "$(setype /var/log)"
check "/var/lib              var_lib_t"            "var_lib_t"           "$(setype /var/lib)"
check "/var/cache            var_t"                "var_t"               "$(setype /var/cache)"
check "/var/tmp              tmp_t"                "tmp_t"               "$(setype /var/tmp)"
check "/var/roothome         admin_home_t"         "admin_home_t"        "$(setype /var/roothome)"
check "/var/lib/containers   container_var_lib_t"  "container_var_lib_t" "$(setype /var/lib/containers)"
check "/var/lib/containers/users"                  "container_var_lib_t" "$(setype /var/lib/containers/users)"

echo "== tmpfiles outcomes =="
check "/var/lib/containers/users is 1777" "1777" "$(stat -c %a /var/lib/containers/users 2>/dev/null)"
[ -d /var/log/journal ] && ok "/var/log/journal exists (persistent journal)" \
    || bad "/var/log/journal exists (persistent journal)" "missing — journald is volatile, logs die on reboot"
# NOT "is the journal persistent right now": on the very first boot it
# cannot be. journald flushes to /var/log/journal once, early, and on a
# fresh install /var does not exist yet — repart is still building the pool,
# so tmpfiles creates the directory well after the flush has run and this
# boot lives out its life in /run. Persistence starts at the second boot,
# verified by rebooting a fresh VM. What first boot can honestly assert is
# that the directory was created such that the next boot picks it up.
check "/var/log/journal mode"  "2755"                 "$(stat -c %a /var/log/journal 2>/dev/null)"
check "/var/log/journal group" "systemd-journal"      "$(stat -c %G /var/log/journal 2>/dev/null)"
# Removed entries must NOT reappear.
for p in /var/games /srv/machines /etc/extensions /var/lib/flatpak; do
    [ -e "$p" ] && bad "$p absent (entry was removed)" "still present" || ok "$p absent (entry was removed)"
done
[ -d /srv/users ] && ok "/srv/users exists" || bad "/srv/users exists" "missing"
check "/srv/users is 1777" "1777" "$(stat -c %a /srv/users 2>/dev/null)"

echo "== NoCOW policy =="
nocow() { case "$(lsattr -d "$1" 2>/dev/null | awk '{print $1}')" in *C*) echo yes ;; *) echo no ;; esac; }
# +C is for data overwritten IN PLACE and nothing else: it implies nodatasum
# and disables compression, and /var mounts compress=zstd:3. /var/tmp is the
# only path we flag wholesale — nothing in it outlives the next boot.
check "/var/tmp is NoCOW"             "yes" "$(nocow /var/tmp)"
check "/var/lib/containers NOT NoCOW" "no"  "$(nocow /var/lib/containers)"
check "/var/cache NOT NoCOW"          "no"  "$(nocow /var/cache)"
# systemd's journal-nocow.conf owns this one, not us.
check "/var/log/journal is NoCOW"     "yes" "$(nocow /var/log/journal)"
# The virt profile flags images/ alone. The PARENT must stay unflagged: +C is
# inherited only by entries created afterwards, so flagging it leaked NoCOW
# into whatever libvirt made next — swtpm/ came up NoCOW on one host and CoW
# on another purely on creation order.
if [ -d /var/lib/libvirt/images ]; then
    check "/var/lib/libvirt/images is NoCOW" "yes" "$(nocow /var/lib/libvirt/images)"
    check "/var/lib/libvirt NOT NoCOW"       "no"  "$(nocow /var/lib/libvirt)"
else
    echo "  SKIP  /var/lib/libvirt absent (no virt profile)"
fi
# /var/lib/incus cannot be checked by behaviour: nothing creates it at boot,
# so a re-added +C line would leave the path missing and pass silently.
# Assert the config instead.
if grep -qE '^h[[:space:]]+/var/(cache|lib/(incus|libvirt))[[:space:]]' /usr/lib/tmpfiles.d/myosi.conf 2>/dev/null; then
    bad "no blanket +C on cache/incus/libvirt" "a parent +C line came back"
else
    ok "no blanket +C on cache/incus/libvirt"
fi

echo "== libvirt first-boot tree (only when the virt profile is present) =="
# repart leaves /var empty, so every RPM-owned path under it is gone and the
# profile's tmpfiles drop-in has to put these back. virtlogd could not create
# /var/log/libvirt itself: every domain start failed with
# "Unable to open /var/log/libvirt/qemu/<domain>.log: Permission denied".
# tmpfiles also applies the file_contexts label rather than the parent's,
# which is why qemu/ can be qemu_var_run_t under a virt_var_lib_t parent.
if command -v virsh >/dev/null 2>&1; then
    check "/var/lib/libvirt/images virt_image_t"   "virt_image_t"   "$(setype /var/lib/libvirt/images)"
    check "/var/lib/libvirt/isos   virt_content_t" "virt_content_t" "$(setype /var/lib/libvirt/isos)"
    check "/var/lib/libvirt/boot   virt_content_t" "virt_content_t" "$(setype /var/lib/libvirt/boot)"
    check "/var/lib/libvirt/qemu   qemu_var_run_t" "qemu_var_run_t" "$(setype /var/lib/libvirt/qemu)"
    check "/var/log/libvirt        virt_log_t"     "virt_log_t"     "$(setype /var/log/libvirt)"
    check "/var/cache/libvirt      virt_cache_t"   "virt_cache_t"   "$(setype /var/cache/libvirt)"
    # setgid, so images dropped in by a member of qemu stay group-writable.
    check "/var/lib/libvirt/images is 2775"  "2775"      "$(stat -c %a /var/lib/libvirt/images 2>/dev/null)"
    check "/var/lib/libvirt/images owner"    "qemu:qemu" "$(stat -c %U:%G /var/lib/libvirt/images 2>/dev/null)"
else
    echo "  SKIP  virsh not in this image (no virt profile)"
fi

echo "== kernel command line =="
# amd_iommu=on was never a valid option: AMD-Vi logs "Unknown option - 'on'"
# and enables itself from IVRS regardless. iommu=pt does the real work, and
# intel_iommu=on is required because CONFIG_INTEL_IOMMU_DEFAULT_ON is unset.
grep -qw 'amd_iommu=on' /proc/cmdline \
    && bad "no amd_iommu=on (the kernel rejects it)" "still on the cmdline" \
    || ok "no amd_iommu=on (the kernel rejects it)"
for k in iommu=pt intel_iommu=on; do
    grep -qw "$k" /proc/cmdline && ok "$k present" \
        || bad "$k present" "missing from /proc/cmdline"
done
# Reaching this script at all proves the initrd still found the verity root
# with gpt-auto; this proves the host-side run, which failed the image policy
# on every boot, is gone.
GENERATOR_FAILURES=$(journalctl -b --no-pager -o cat 2>/dev/null | grep -c 'generator.* failed with exit status')
check "no failed generators this boot" "0" "$GENERATOR_FAILURES"

echo "== operator tooling =="
# lspci used to arrive only as some sysext's transitive dependency, so a host
# with none merged could not identify its own hardware.
command -v lspci >/dev/null 2>&1 && ok "lspci present (pciutils in base)" \
    || bad "lspci present (pciutils in base)" "missing"
# The bridge lives in base, not the virt sysext: a containers-only host wants
# the same link. Running it exercises the myosi wrapper's directory scan too.
[ -x /usr/libexec/myosi/bridge-setup ] && ok "bridge-setup ships in base" \
    || bad "bridge-setup ships in base" "missing or not executable"
if BRIDGE_OUT=$(/usr/local/bin/myosi bridge-status 2>&1) \
        && [[ $BRIDGE_OUT == *br0* ]]; then
    ok "myosi bridge-status dispatches"
else
    bad "myosi bridge-status dispatches" "$(printf '%s' "$BRIDGE_OUT" | head -1)"
fi

echo "== root image =="
# The root is a file on the images partition, attached in the initrd. On the
# 20G test disk the partition must have grown to its 5G floor on this first
# boot, with the file system following it.
IMAGES=/run/myosi/images
check "images partition mounted" "ext4" "$(findmnt -no FSTYPE "$IMAGES" 2>/dev/null)"
check "images partition labelled images" "images" "$(lsblk -no PARTLABEL "$(findmnt -no SOURCE "$IMAGES" 2>/dev/null)" 2>/dev/null)"
check "images file system grew with its partition" "yes" \
    "$([ "$(df --output=size -B1G "$IMAGES" 2>/dev/null | tail -1 | tr -d ' ')" -ge 4 ] && echo yes || echo no)"
check "one root image after install" "1" "$(find "$IMAGES" -maxdepth 1 -name '*.root.raw' 2>/dev/null | wc -l)"
ROOT_LOOP=$(lsblk -nrspo NAME,TYPE /dev/mapper/root 2>/dev/null | awk '$2=="loop"{n=$1} END{print n}')
check "root comes from a loop device" "yes" "$([ -n "$ROOT_LOOP" ] && echo yes || echo no)"
check "root image is on the images partition" \
    "$(findmnt -no MAJ:MIN "$IMAGES" 2>/dev/null | tr -d ' ')" \
    "$(losetup --noheadings --output BACK-MAJ:MIN "${ROOT_LOOP:-/dev/null}" 2>/dev/null | tr -d ' ')"
check "root image attached read-only" "1" "$(losetup --noheadings --output RO "${ROOT_LOOP:-/dev/null}" 2>/dev/null | tr -d ' ')"
check "root image owned by root" "0:0" "$(stat -c %u:%g "$IMAGES"/*.root.raw 2>/dev/null)"
check "$IMAGES var_lib_t" "var_lib_t" "$(setype "$IMAGES")"
check "boot disk recorded" "yes" "$([ -b /run/myosi/boot-disk ] && echo yes || echo no)"
check "data volume on the boot disk" "$(readlink -f /run/myosi/boot-disk)" \
    "$(lsblk -ndpo PKNAME "$(/usr/libexec/myosi/data-device 2>/dev/null)" 2>/dev/null)"
# With the disk named, repart finds nothing left to do and exits 0.
check "systemd-repart has nothing to change" "0" "$(systemctl show -p ExecMainStatus --value systemd-repart.service 2>/dev/null)"

echo "== boot partition =="
# /efi comes from a generator that reads the boot loader's report; a missing
# mount here means the generator wrote nothing and updates have no ESP.
check "/efi is the partition this system booted from" "yes" \
    "$(/usr/libexec/myosi/esp-check >/dev/null 2>&1 && echo yes || echo no)"

echo "== boot health =="
# The check that gates boot blessing: a false failure here would send every
# updated host back to its previous image after three boots.
HEALTH_OUT=$(/usr/libexec/myosi/health-check 2>&1) && ok "health-check passes" \
    || bad "health-check passes" "$HEALTH_OUT"

echo "== security finalization =="
# The bootstrap LUKS key must live only in the verity root / initrd. A copy
# on the ESP is readable offline by anyone holding the disk, and no runtime
# consumer reads it there.
check "no bootstrap LUKS key on the ESP" "no" \
    "$([ -e /efi/keys/data.key ] && echo yes || echo no)"

# The image declares with-systemd-homed; the factory tree and the live /etc
# must both carry pam_systemd_home in the stacks local (system-auth) and
# remote (password-auth, used by sshd) logins go through.
check "authselect.conf selects with-systemd-homed" "yes" \
    "$(grep -q '^with-systemd-homed' /usr/share/factory/etc/authselect/authselect.conf && echo yes || echo no)"
for stack in system-auth password-auth; do
    check "factory authselect/$stack has pam_systemd_home" "yes" \
        "$(grep -q pam_systemd_home /usr/share/factory/etc/authselect/$stack && echo yes || echo no)"
    check "/etc/pam.d/$stack has pam_systemd_home" "yes" \
        "$(grep -q pam_systemd_home /etc/pam.d/$stack && echo yes || echo no)"
done
check "authselect configuration valid" "0" \
    "$(authselect check >/dev/null 2>&1; echo $?)"

# The operator-facing check exists in every image, even when nothing is
# wrong. Only assert dispatch here; its own logic needs a real data-luks and
# reports warnings/errors on an unprovisioned first boot.
if [ -x /usr/local/bin/myosi ]; then
    check "myosi security-check dispatches" "yes" \
        "$(case "$(/usr/local/bin/myosi --list 2>/dev/null)" in *security-check*) echo yes ;; *) echo no ;; esac)"
fi

echo "== disk health =="
check "btrfs-scrub.timer enabled" "enabled" "$(systemctl is-enabled btrfs-scrub.timer 2>/dev/null)"
check "btrfs-scrub.timer active"  "active"  "$(systemctl is-active btrfs-scrub.timer 2>/dev/null)"
# smartd is enabled but ConditionVirtualization=no keeps it from starting here.
check "smartd.service enabled"    "enabled" "$(systemctl is-enabled smartd.service 2>/dev/null)"
for tool in smartctl nvme fwupdmgr; do
    check "$tool present" "yes" "$(command -v "$tool" >/dev/null && echo yes || echo no)"
done
check "fwupd uefi_capsule disabled" "DisabledPlugins=uefi_capsule" \
    "$(grep -m1 '^DisabledPlugins=' /etc/fwupd/fwupd.conf 2>/dev/null)"

echo "== mounts =="
for u in var.mount home.mount srv.mount; do
    check "$u active" "active" "$(systemctl is-active "$u" 2>/dev/null)"
done
check "/etc is an overlay" "overlay" "$(findmnt -no FSTYPE /etc 2>/dev/null)"
check "/ is erofs (verity root)" "erofs" "$(findmnt -no FSTYPE / 2>/dev/null)"

# The one data subvolume that must NOT mount at boot. A stray [Install] would
# silently undo that, so assert loaded + inactive + static.
check "var-mnt-backups.mount loaded"       "loaded"   "$(systemctl show -p LoadState --value var-mnt-backups.mount 2>/dev/null)"
check "var-mnt-backups.mount NOT active"   "inactive" "$(systemctl is-active var-mnt-backups.mount 2>/dev/null)"
check "var-mnt-backups.mount NOT enabled"  "static"   "$(systemctl is-enabled var-mnt-backups.mount 2>/dev/null)"
check "/mnt/backups exists, unmounted"     ""         "$(findmnt -no TARGET /var/mnt/backups 2>/dev/null)"

echo "== container user namespaces =="
check "containers subuid owner resolves" "0: containers 2000000 1000000" "$(getsubids containers 2>/dev/null)"

echo "== console =="
check "kmsconvt@ enabled" "enabled" "$(systemctl is-enabled kmsconvt@.service 2>/dev/null)"
check "getty@ disabled"  "disabled" "$(systemctl is-enabled getty@.service 2>/dev/null)"

echo "== boot loader =="
check "systemd-boot-update enabled" "enabled" "$(systemctl is-enabled systemd-boot-update.service 2>/dev/null)"
check "systemd-boot-update active"  "active"  "$(systemctl is-active systemd-boot-update.service 2>/dev/null)"
loader_info() { grep -aoE -m1 'LoaderInfo: systemd-boot [^ #]+' "$1" 2>/dev/null | head -1; }
IMAGE_LOADER=$(loader_info /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed)
SHIM_STAGE2=$(find /efi/EFI/BOOT -maxdepth 1 -iname grubx64.efi 2>/dev/null | head -1)
check "image ships a signed sd-boot" "yes" "$([ -n "$IMAGE_LOADER" ] && echo yes || echo no)"
check "shim second stage matches image sd-boot" "$IMAGE_LOADER" "$(loader_info "$SHIM_STAGE2")"

echo "== units =="
# systemd-tpm2-setup fails on first boot (writes the anchor secret, then
# exits 1 on "NvPCRs already initialized"). Tracked separately; allowlisted
# here so this job reports real regressions instead of a known red.
ALLOWED_FAILED="systemd-tpm2-setup.service"
FAILED=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | sort | tr '\n' ' ')
UNEXPECTED=""
for u in $FAILED; do
    case " $ALLOWED_FAILED " in *" $u "*) : ;; *) UNEXPECTED="$UNEXPECTED $u" ;; esac
done
[ -z "$UNEXPECTED" ] && ok "no unexpected failed units (failed: ${FAILED:-none})" \
    || bad "no unexpected failed units" "unexpected:$UNEXPECTED"

echo "== containers (only when the profile is present) =="
if command -v podman >/dev/null 2>&1; then
    check "root graphroot is stock" "/var/lib/containers/storage" \
        "$(podman info --format '{{.Store.GraphRoot}}' 2>/dev/null)"
    check "root runroot is stock"   "/run/containers/storage" \
        "$(podman info --format '{{.Store.RunRoot}}' 2>/dev/null)"
else
    echo "  SKIP  podman not in this image (base profile)"
fi

echo
echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
