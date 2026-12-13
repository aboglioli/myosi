Features. One directory per capability; `base` is always part of the image, the others are chosen with
`FEATURES` (default: `DEFAULT_FEATURES` in `config/image.conf`).

    packages.txt       packages to install
    packages.verify    packages that must be installed, or with a leading ! must not be
    rootfs/            files copied onto the root at their final path; {{IMAGE_NAME}}, {{VERSION}},
                       {{IMAGE_ARCH}}, {{RELEASE_URL}} and {{FEDORA_RELEASE}} are filled in
    kernel-module.sh   recipe for an out-of-tree kernel module (below)
    cmdline.txt        kernel arguments added to the UKI command line

Every file is optional, so a new feature is a new directory. Services a feature wants enabled go in its own
`rootfs/usr/lib/systemd/system-preset/60-<name>.preset`; systemd merges the presets of all features.

Out-of-tree kernel modules, one recipe per module set.

A feature's `kernel-module.sh` is built when the feature is selected. `scripts/build-kernel-modules.sh` prepares the kernel headers and compiler,
then calls the recipe. Modules must come out as RPMs: their `Requires: kernel-uname-r` makes dnf install
the kernel they were built for, and the signing step signs exactly the module files those RPMs ship.

A recipe defines:

    BUILD_PACKAGES=(...)          packages to install before building (optional)
    build_module <kernel-version> <work-dir> <rpm-output-dir>

and leaves the finished `.rpm` files in `<rpm-output-dir>`. Kernel headers, `gcc` and `make` are already there.
