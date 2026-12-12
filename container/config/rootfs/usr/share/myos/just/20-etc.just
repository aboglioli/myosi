[group('etc')]
etc-list: _root
    @find /.etc/etc -mindepth 1 -not -type d | sed 's|^/.etc/etc||' | sort

[group('etc')]
etc-reset path: _root
    #!/usr/bin/env bash
    set -euo pipefail
    rm -rf "/.etc/etc/{{trim_start_match(path, '/')}}"
    echo "Reboot so the image's version of {{path}} shows again."
