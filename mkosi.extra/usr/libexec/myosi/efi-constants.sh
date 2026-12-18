# shellcheck shell=bash
# Source beside a shipped command. The constants are read by the scripts that source this file.
# shellcheck disable=SC2034
# efivarfs names end in a fixed vendor GUID. The PARTUUID of the ESP is the
# value of LoaderDevicePartUUID, not the GUID in its file name.
readonly EFIVARS=/sys/firmware/efi/efivars

# systemd Boot Loader Interface: https://systemd.io/BOOT_LOADER_INTERFACE/
readonly SYSTEMD_LOADER_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
readonly EFI_LOADER_PARTITION=$EFIVARS/LoaderDevicePartUUID-$SYSTEMD_LOADER_GUID
readonly EFI_BOOT_COUNT_PATH=$EFIVARS/LoaderBootCountPath-$SYSTEMD_LOADER_GUID
readonly EFI_PARTUUID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
