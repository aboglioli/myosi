# Finding the kernel installed in a root directory. Source it; do not execute it.

installed_kernel_version() {
    local root=$1
    find "$root/usr/lib/modules" -mindepth 1 -maxdepth 1 -printf '%f\n' | head -1
}
