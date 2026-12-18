# Host LAN bridge. One bridge serves libvirt, podman and incus alike, so it
# lives in the base image rather than in a sysext.

# Create the LAN bridge over the default-route iface; rolls back by itself if the link does not return.
[group('network')]
bridge-create *args:
    @/usr/libexec/myosi/bridge-setup create "$@"

# Show the bridge, its ports and its address. Read-only, no root needed.
[group('network')]
bridge-status *args:
    @/usr/libexec/myosi/bridge-setup status "$@"

# Remove the bridge this command created and bring the original connection back.
[group('network')]
bridge-delete *args:
    @/usr/libexec/myosi/bridge-setup delete "$@"
