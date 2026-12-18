# Update base image + enabled sysexts atomically via systemd-sysupdate.
# The repo is public: transfers fetch straight from the GitHub release
# (url-file source + SHA256SUMS manifest) — no gh auth, no local cache
# staging. Base root/verity/UKI and feature-enabled sysexts live in ONE
# sysupdate.d dir sharing @v, so a version is only ever offered when
# every enabled transfer has assets for it. Calls the systemd-sysupdate
# binary directly (the `sysupdate` symlink), not updatectl:
# systemd-sysupdated's F44 SELinux sandbox silently denies loop devices
# and dosfs_t /efi writes (details in lib.sh sysupdate_env).

# ------- update ----------------------------------------------------

[group('update')]
update *args:
    @/usr/libexec/myosi/update "$@"

# Boot the previous image: once (default), `pin` it as the default, or `unpin`.
[group('update')]
rollback *action:
    @/usr/libexec/myosi/rollback "$@"

# Run the checks that decide whether a boot is marked good. Reports only.
[group('update')]
health:
    @/usr/libexec/myosi/health-check

# ------- status ----------------------------------------------------

[group('update')]
status:
    #!/usr/bin/env bash
    set -euo pipefail
    . /usr/libexec/myosi/lib.sh
    sysupdate_env

    if command -v "$SYSUPDATE" >/dev/null; then
        echo "== host + extensions =="
        "$SYSUPDATE" list --no-pager 2>/dev/null | sed 's/^/  /' || true
        echo
        echo "== features =="
        "$SYSUPDATE" features --no-pager 2>/dev/null | sed 's/^/  /' || true
        echo
    fi

    echo "== sysext store (/var/lib/myosi/extensions) =="
    find /var/lib/myosi/extensions -maxdepth 1 -type f -name '*.raw' -printf '  %f\n' 2>/dev/null | sort || true
    echo
    echo "== selected for merge (/var/lib/extensions) =="
    find /var/lib/extensions -maxdepth 1 -name '*.raw' -printf '  %f\n' 2>/dev/null | sort || true
    echo
    echo "== active sysexts =="
    systemd-sysext list --no-pager 2>/dev/null || true

# ------- vacuum ----------------------------------------------------

[group('update')]
vacuum:
    #!/usr/bin/env bash
    set -euo pipefail
    . /usr/libexec/myosi/lib.sh
    require_root
    sysupdate_env

    command -v "$SYSUPDATE" >/dev/null || { echo "ERROR: $SYSUPDATE is required" >&2; exit 4; }
    # Vacuum deletes boot images from /efi: only from the partition this system booted from.
    /usr/libexec/myosi/esp-check
    "$SYSUPDATE" vacuum 2>/dev/null || true
