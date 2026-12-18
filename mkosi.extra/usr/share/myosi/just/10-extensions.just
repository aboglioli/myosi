# Enable, disable, and list sysext features. Features + transfers live in
# /usr/lib/sysupdate.d (same dir as the base image transfers — shared @v
# generation); raws land in the versioned store /var/lib/myosi/extensions
# and sysext-select links exactly one version into /var/lib/extensions.

[group('extensions')]
extension-enable name version="":
    @/usr/libexec/myosi/extension-enable "$@"

[group('extensions')]
extension-disable name:
    @/usr/libexec/myosi/extension-disable "$@"

[group('extensions')]
extension-list:
    #!/usr/bin/env bash
    set -euo pipefail
    . /usr/libexec/myosi/lib.sh
    sysupdate_env

    echo "== features (enabled state includes /etc drop-ins) =="
    feature_fallback() {
        local f name state
        for f in "$SU_DIR"/*.feature; do
            [ -e "$f" ] || continue
            name=${f##*/}; name=${name%.feature}
            state=disabled
            if [ -f "/etc/sysupdate.d/${name}.feature.d/enable.conf" ] && \
               grep -q '^Enabled=true' "/etc/sysupdate.d/${name}.feature.d/enable.conf" 2>/dev/null; then
                state=enabled
            fi
            printf '  %-24s %s\n' "$name" "$state"
        done
    }
    if command -v "$SYSUPDATE" >/dev/null; then
        out=$("$SYSUPDATE" features --no-pager 2>/dev/null) || out=""
        if [ -n "$out" ]; then
            printf '%s\n' "$out" | sed 's/^/  /'
        else
            echo "  (sysupdate features unavailable as this user — showing feature files)"
            feature_fallback
        fi
    else
        feature_fallback
    fi
    echo
    echo "== sysexts on disk =="
    echo "-- /usr/share/myosi/extensions/  (verity-baked baselines) --"
    find /usr/share/myosi/extensions -maxdepth 1 -type f -name '*.raw' -printf '  %f\n' 2>/dev/null | sort || true
    echo "-- /var/lib/myosi/extensions/  (sysupdate store, versioned) --"
    find "$STORE" -maxdepth 1 -type f -name '*.raw' -printf '  %f\n' 2>/dev/null | sort || true
    echo "-- /var/lib/extensions/  (selected for merge) --"
    find /var/lib/extensions -maxdepth 1 -name '*.raw' -printf '  %f\n' 2>/dev/null | sort || true
    echo
    echo "== active sysexts (merged into /usr) =="
    systemd-sysext list --no-pager 2>/dev/null || true
