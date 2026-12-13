# myosc

A read-only, dm-verity protected Fedora-based OS, built entirely from a `Containerfile`. Nothing here uses
mkosi, bootc or ostree, and nothing reads files from outside this folder.

A build installs a fresh root with `dnf5`, lays this folder's configuration over it, seals it, and
writes a signed, bootable disk image.

## Quick start

```bash
EXTRA_CMDLINE="console=ttyS0" ./build.sh image   # build everything into out/
./vm.sh fresh                                    # boot it in qemu; log in as root, password "myosc"
./plan-partitions.sh 128G                        # preview how first boot partitions a 128G disk
```

`just` wraps the same steps (`just build`, `just vm fresh`, `just stage rootfs`, `just plan 128G`). `just check`
needs no build: it lints every script, validates the feature directories and runs the tests in `tests/`.

## Build modes and faster iteration

`BUILD_MODE=release` (the default) compresses the root with erofs zstd level 19 and the initrd with zstd
level 19: the smallest artifacts, for anything you ship. `BUILD_MODE=dev ./build.sh image` uses zstd levels
1 and 3 instead: much faster to build, larger files. Only the `sealed-root`, `initrd` and `image` stages
depend on the mode, so switching does not reinstall packages.

Other ways to shorten a test cycle:

- `FEATURES="" ./build.sh image` builds only `base` and skips containers, VMs and the NVIDIA module build.
- dnf downloads are cached between builds, so a changed package list only fetches the new packages.
- `./build.sh rootfs`, `kernel-modules`, `initrd` or `sealed-root` build up to one stage and stop. Inspect
  it with `podman run --rm -it myosc-rootfs ls /rootfs` (the initrd is at `/initrd-root`).

## Layout

```
Containerfile           the build, one stage per step; it only wires scripts and config together
build.sh                host: creates the keys, runs podman           (./build.sh image)
vm.sh                   host: boots the newest image in qemu          (./vm.sh fresh)
plan-partitions.sh      host: previews the partition layout for a disk size
scripts/                the build steps; each does one thing and documents its inputs at the top
scripts/lib/            shell libraries the steps source: features, identity, signing keys, build profile, overlays
config/
  image.conf            the image identity: name, architecture, Fedora release, release URL, default features
  features/<name>/      everything one capability adds: packages.txt, packages.verify, rootfs/, kernel-module.sh, cmdline.txt
  initrd/               the initrd: packages.txt, modules.txt and the rootfs/ laid over it
  partitions/           partition definitions: sizes, weights, encryption
  boot/                 boot loader settings
```

## Build pipeline

| Stage | Script | Result |
|---|---|---|
| `rootfs` | `install-packages.sh`, `configure-rootfs.sh`, `snapshot-factory-etc.sh` | Installed root, configured, `/etc` moved to `/usr/share/factory/etc` |
| `initrd` | `install-packages.sh`, `assemble-initrd.sh`, `copy-initrd-modules.sh`, `pack-initrd.sh` | `initrd.cpio.zst` |
| `sealed-root` | `seal-root.sh` | `root.erofs`, `root.verity`, `root.hash` |
| `kernel-modules` | `build-kernel-modules.sh`, `sign-kernel-modules.sh` (signing runs in `rootfs`) | Signed module RPMs |
| `image` | `build-boot-chain.sh`, `build-uki.sh`, `build-disk-image.sh` | Signed boot files, `myosc_<version>_x86-64.raw` |

`./build.sh image` produces in `out/`: the disk image, the signed UKI (`.efi`), `boot.der` (the signing
certificate), the sealed root files and `root.verity-sig`. `./build.sh rootfs` and `./build.sh initrd`
build one stage into a local image to inspect it.

The build needs `--security-opt label=disable`, which `build.sh` sets: with SELinux active inside the build
container, package scriptlets cannot create users once the policy is installed in the new root.

## How it boots

```
firmware -> systemd-boot (our key) -> UKI (our key, with CPU microcode and a signed TPM policy)
  initrd: veritysetup, root hash from the kernel command line, its signature checked by the kernel
          against the firmware key database -> /sysroot (erofs, read-only)
          systemd-repart        creates slot B and the data partition on first boot
          myosc-unlock-data      unlocks the LUKS2 data partition as /dev/mapper/data
          sysroot-.etc.mount    mounts the btrfs subvolume /etc at /sysroot/.etc
          myosc-etc-prepare      creates the overlay layers and labels them and the state subvolumes
          sysroot-etc.mount     overlay: lower /usr/share/factory/etc, upper /.etc/etc
  root:   var.mount, home.mount, srv.mount, efi.mount, multi-user.target
```

State lives in four btrfs subvolumes of the data partition: `/var`, `/home`, `/srv` and `/etc` (the overlay
layers). A file nobody touched keeps following the image; a file this host changed lives in the upper layer.

## Features

The image is `base` plus the features in `FEATURES`: `firmware`, `laptop`, `devel`, `containers` (podman, Incus,
distrobox), `virt` (QEMU/KVM, libvirt, swtpm), `nvidia` and `desktop`. A feature is a directory in
`config/features/`; see the README there for what it may hold.

The desktop is niri on greetd with tuigreet, PipeWire audio, Bluetooth, and Flatpak (Flathub is added on
first network connection) for applications; foot is the terminal and browsers come as Flatpaks. `packages.verify` checks
that RPM Fusion's full ffmpeg really replaced Fedora's, since the browser's H.264 support depends on it.
With a display manager installed the default boot target is `graphical.target`.

The NVIDIA driver uses the open kernel modules (Turing and newer GPUs). `config/features/nvidia/kernel-module.sh`
rebuilds the module from RPM Fusion's source for the exact kernel the root installs, and
`scripts/sign-kernel-modules.sh` signs it with the boot key. Any other out-of-tree module (ZFS, ...) is one more
recipe in its own feature directory; see the README there. The kernel only loads signed modules
(`module.sig_enforce=1`), so enrol `boot.der` on the host before the driver can load. Without a GPU nothing
loads and nothing fails.

## Partitions

All partitions are defined in `config/partitions/*.conf`. The same files are used to build the disk image and,
shipped inside the root and the initrd, by `systemd-repart` on first boot.

| File | Partition | Size |
|---|---|---|
| `00-esp.conf` | EFI system partition | 2G fixed |
| `10-root-a-verity-sig.conf`, `20-root-b-verity-sig.conf` | Signed root hash | 16K fixed each |
| `11-root-a-verity.conf`, `21-root-b-verity.conf` | dm-verity hash trees | 400M fixed each |
| `12-root-a.conf`, `22-root-b.conf` | Root slots A and B | 5G to 20G, weight 200 |
| `90-data.conf` | Encrypted `/var`, `/home`, `/srv`, `/etc` | at least 256M, no maximum, weight 1000 |

Fixed partitions have `Weight=0`, so only the slots and data share the free space. Slots A and B have equal
settings so an update can always swap them. To change the split, edit the numbers in these files and run
`./plan-partitions.sh <disk-size>` to see the result before building.

With the shipped values, first boot gives:

| Disk | Slot A | Slot B | Data |
|---|---|---|---|
| 16G | 5G | 5G | 3.2G |
| 32G | 5G | 5G | 19.2G |
| 64G | 8.7G | 8.7G | 43.7G |
| 128G | 17.8G | 17.8G | 89.4G |
| 256G and larger | 20G | 20G | the rest |

The disk image carries only the partitions that have a file in `config/partitions/disk-image/`: the ESP,
slot A and its verity partition. Those files add this build's content (UUIDs, block data). The partitions
without one are created on first boot.

## Changing things

| To | Edit |
|---|---|
| Add or remove a package | `packages.txt` of a feature in `config/features/`, or a new feature directory built with `FEATURES="desktop mylist"` |
| Add a file, unit or setting to the OS | a file under `rootfs/` of the feature that needs it (`base` for everything), at its final path |
| Change what the initrd does | `config/initrd/rootfs/`; every `.service` and `.mount` unit there is enabled automatically |
| Build an out-of-tree kernel module | `kernel-module.sh` in a feature directory |
| Add a kernel module to the initrd | `config/initrd/modules.txt` |
| Change kernel arguments | `cmdline.txt` of a feature (`base` for all hosts), or `EXTRA_CMDLINE` for one build |
| Resize the slots or data | `config/partitions/*.conf`, checked with `./plan-partitions.sh` |
| Rename the image, change the release or architecture | `config/image.conf` |
| Leave a feature out | drop it from `FEATURES`, for example `FEATURES="firmware containers"` is a headless server without NVIDIA, VMs or desktop |
| Add an operator recipe | drop a `*.just` file in `/etc/myosc/just` on a host, or `config/features/base/rootfs/usr/share/myosc/just` in the image |

## The myosc command

`sudo myosc` lists the recipes; `myosc <recipe>` runs one. Every `*.just` file under `/usr/share/myosc/just`
and `/etc/myosc/just` is imported, so a feature adds recipes by shipping a file.

| Group | Recipes |
|---|---|
| update | `update`, `check-update`, `versions`, `status`, `rollback`, `vacuum` |
| security | `secure-boot`, `verity`, `security-check`, `data-seal`, `enroll-keys` |
| etc | `etc-list`, `etc-reset` |
| hardware | `power`, `firmware-update`, `hardware` |
| network | `network`, `wifi`, `firewall` |

`myosc update` is an A/B update through `systemd-sysupdate` (`usr/lib/sysupdate.d`): the new root, verity tree and
signature go to the idle slot and the signed UKI is written last, with three boot tries. systemd-boot falls
back to the previous UKI if the new system never boots. `scripts/stage-release.sh` turns the build output
into the files and `SHA256SUMS` the transfers download; edit the `Path=` of the transfers to your release URL.

## Security chain

- Firmware starts systemd-boot directly, with no shim. The boot certificate is the PK, KEK and db key.
  `loader/keys/auto` on the ESP enrols it when the firmware is in Setup Mode: automatically in a VM, after a
  15 second warning on hardware.
- The kernel only accepts a root whose verity root hash is signed by a key in that database
  (`dm_verity.require_signatures=1`); the signature rides in the initrd inside the signed UKI.
- `myosc data-seal` binds the disk key to the TPM through the signed policy in the UKI (PCR 11), adds a
  recovery key and removes the bootstrap key. Run `myosc security-check` before trusting a host.

## Before real hardware

- `keys/data.key` is the bootstrap LUKS key and sits in the initrd on the unencrypted ESP. Add a passphrase
  or TPM2 keyslot with `systemd-cryptenroll`, then remove slot 0 with `cryptsetup luksKillSlot`.
- Put the firmware in Secure Boot Setup Mode (clear the platform key) so the boot certificate enrols itself. Modules are signed with the same key, so NVIDIA loads once it is enrolled.
- SELinux is enforcing. Add `audit=1` to the command line to see denials.
- Two myosc disks attached at once can collide on the `esp` and `data` partition labels.
- First boot takes the root password from the `passwd.hashed-password.root` credential, or prompts for it.
- The disk needs at least 13G for both slots and a data partition.
