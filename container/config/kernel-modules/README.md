Out-of-tree kernel modules, one recipe per module set.

A recipe `<name>.sh` is built when `<name>` is in `PACKAGE_LISTS`, so `nvidia.sh` goes with
`config/packages/nvidia.txt`. `scripts/build-kernel-modules.sh` prepares the kernel headers and compiler,
then calls the recipe. Modules must come out as RPMs: their `Requires: kernel-uname-r` makes dnf install
the kernel they were built for, and the signing step signs exactly the module files those RPMs ship.

A recipe defines:

    BUILD_PACKAGES=(...)          packages to install before building (optional)
    build_module <kernel-version> <work-dir> <rpm-output-dir>

and leaves the finished `.rpm` files in `<rpm-output-dir>`. Kernel headers, `gcc` and `make` are already there.
