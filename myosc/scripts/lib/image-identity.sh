# The image identity from config/image.conf and the names derived from it and from the architecture.
# Source it; do not execute it. IMAGE_CONFIG selects another file (default /config/image.conf).

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

IMAGE_CONFIG=${IMAGE_CONFIG:-/config/image.conf}
# shellcheck source=/dev/null
source "$IMAGE_CONFIG"
# shellcheck disable=SC2034
readonly IMAGE_NAME IMAGE_ARCH FEDORA_RELEASE RELEASE_URL DEFAULT_PACKAGE_LISTS

# Fields per architecture: EFI file suffix, boot-menu file name, qemu system, firmware variables file.
architecture_field() {
    local field=$1
    case "$IMAGE_ARCH:$field" in
        x86-64:efi_suffix) echo x64 ;;
        x86-64:efi_removable) echo BOOTX64.EFI ;;
        x86-64:qemu_system) echo qemu-system-x86_64 ;;
        aarch64:efi_suffix) echo aa64 ;;
        aarch64:efi_removable) echo BOOTAA64.EFI ;;
        aarch64:qemu_system) echo qemu-system-aarch64 ;;
        *) die "Unsupported architecture or field: $IMAGE_ARCH $field" ;;
    esac
}

# artifact_name <version> <suffix>: myosc_2026.12.13.01_x86-64.raw
artifact_name() {
    echo "${IMAGE_NAME}_$1_${IMAGE_ARCH}$2"
}

boot_loader_file() {
    echo "systemd-boot$(architecture_field efi_suffix).efi"
}

uki_stub_file() {
    echo "linux$(architecture_field efi_suffix).efi.stub"
}
