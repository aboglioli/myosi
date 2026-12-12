# shellcheck shell=bash disable=SC2034
# NVIDIA open kernel modules (Turing and newer), rebuilt from the source RPM inside RPM Fusion's akmod-nvidia.

BUILD_PACKAGES=(rpm-build kmodtool elfutils-libelf-devel dnf5-plugins)

build_module() {
    local kernel_version=$1 workdir=$2 rpm_output=$3 source_rpm

    dnf5 --assumeyes download akmod-nvidia --destdir="$workdir/akmod"
    (cd "$workdir/akmod" && rpm2cpio ./akmod-nvidia-*.rpm | cpio --extract --make-directories --quiet)
    source_rpm=$(find "$workdir/akmod/usr/src/akmods" -name 'nvidia-kmod-*.src.rpm' | head -1)

    dnf5 --assumeyes --setopt=install_weak_deps=False builddep "$source_rpm"
    rpmbuild --rebuild "$source_rpm" \
        --define "_topdir $workdir/rpmbuild" \
        --define "kernels $kernel_version" \
        --define "kmod_name nvidia" \
        --define "_with_kmod_nvidia_open 1" \
        --target x86_64

    find "$workdir/rpmbuild/RPMS" -name 'kmod-nvidia-*.rpm' -not -name '*debug*' -exec cp {} "$rpm_output/" \;
}
