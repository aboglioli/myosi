# Inspect and undo this host's /etc changes.
#
# /etc is not a filesystem. It is an overlay of two directories:
#
#     lower   /usr/share/factory/etc   the image's defaults, read-only
#     upper   /.etc/etc                what this host changed
#
# Anything nobody touched here is read straight from the image, so it
# updates when the image does. The moment a file is written, overlayfs
# copies it into the upper and this host owns it from then on.
#
# That makes the upper an exact list of local changes — no diffing, and
# nothing to remember to check after an upgrade.

# What has this host changed, compared to the image it runs?
[group('etc')]
etc-list:
    @/usr/libexec/myosi/etc-list

# Show the content difference between /etc and the image's defaults.
[group('etc')]
etc-diff *path:
    @/usr/libexec/myosi/etc-diff "$@"

# Stop overriding a path, so it follows the image again. Needs a reboot.
[group('etc')]
etc-reset path:
    @/usr/libexec/myosi/etc-reset "$@"

# List overrides that no longer override anything, and offer to drop them.
[group('etc')]
etc-prune *apply:
    @/usr/libexec/myosi/etc-prune "$@"
