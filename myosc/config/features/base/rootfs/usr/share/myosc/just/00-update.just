# Updates are A/B: the new root, its verity tree and signature are written to the idle slot, then the
# signed UKI that points at them is written last. systemd-boot counts boot attempts on the new UKI and
# falls back to the previous one if the new system never reports a healthy boot.

sysupdate := "/usr/lib/systemd/systemd-sysupdate"

[group('update')]
update *args: _root
    {{sysupdate}} --verify=no {{args}} update
    @echo "Reboot to run the new version. Check it with 'myosc status'."

[group('update')]
check-update:
    {{sysupdate}} --verify=no check-new

[group('update')]
versions:
    {{sysupdate}} --verify=no list

[group('update')]
status:
    @echo "running   $(. /usr/lib/os-release && echo "$IMAGE_VERSION")"
    @echo "slot      $(findmnt --noheadings --output SOURCE /usr 2>/dev/null || findmnt --noheadings --output SOURCE /)"
    @bootctl status --no-pager 2>/dev/null | sed -n '/Boot Loader Entries/,$p' | head -30

[group('update')]
rollback: _root
    #!/usr/bin/env bash
    set -euo pipefail
    previous=$(ls -1 /efi/EFI/Linux/myosc_*.efi | grep -v "$(. /usr/lib/os-release && echo "$IMAGE_VERSION")" | tail -1)
    [ -n "$previous" ] || { echo "no previous version on the ESP" >&2; exit 1; }
    bootctl set-default "$(basename "$previous")"
    echo "Next boot runs $(basename "$previous")."

[group('update')]
vacuum: _root
    {{sysupdate}} --verify=no vacuum

[private]
_root:
    @/usr/libexec/myosc/require-root
