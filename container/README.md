# myos: a Fedora-based immutable OS built from a Containerfile

A fresh, self-contained build of a read-only OS. Nothing here reads the rest of the repository, and nothing
uses mkosi, bootc or ostree. A `Containerfile` installs a root with `dnf5 --installroot`, applies the
configuration in this folder, and seals it with plain tools.

## What it produces

| Artifact | What it is |
|---|---|
| `myos_<version>_x86-64.raw` | Disk image: ESP, root-A (erofs) and its dm-verity hash partition |
| `myos_<version>_x86-64.efi` | Signed UKI: kernel, initrd and a command line that pins the verity root hash |
| `root.erofs`, `root.verity`, `root.hash` | The sealed root, its hash tree and the root hash |
| `initrd.cpio.zst` | systemd initrd, also embedded in the UKI |
| `boot.der` | Signing certificate in DER form for `mokutil --import` |

## Build and boot

```bash
./build.sh image                        # keys on first run, artifacts in out/
EXTRA_CMDLINE="console=ttyS0" ./build.sh image   # serial console for the VM
./vm.sh fresh                           # boot a copy of the image in qemu (root password: myos)
```

`./build.sh rootfs` and `./build.sh initrd` build one stage into a local image (`myos-rootfs`, `myos-initrd`).
Build arguments, set as environment variables: `CONTAINERS=no` drops podman, `FIRMWARE=yes` adds
`linux-firmware` and microcode, `MYOS_VERSION` and `SOURCE_DATE_EPOCH` pin the version and timestamps.

Rootless podman works. The build needs `--security-opt label=disable` (set by `build.sh`): with SELinux
active inside the build container, `systemd-sysusers` in package scriptlets fails once the policy is
installed in the new root.

## Layout

```
Containerfile      toolbox, rootfs, initrd, sealed-root, image, artifacts
build.sh           keys and podman invocations
vm.sh              qemu with OVMF, a TPM-less disk and a root password credential
packages/          one list per concern (base, containers, firmware, initrd)
rootfs/            files copied over the installed root (units, presets, sysctl, os-release, /etc defaults)
initrd/            files copied into the initrd (the /etc overlay and data unlock units, module list)
repart/runtime/    partition definitions shipped in the root and the initrd; first boot adds slot B and data
boot/              kernel command line and sd-boot configuration
```

## How the root is built

1. **Packages.** `dnf5 --installroot=/rootfs --use-host-config` with weak dependencies and docs off.
2. **Configuration.** `rootfs/` is copied over the tree; `systemctl --root` applies the preset.
3. **Factory `/etc`.** The installed `/etc` moves to `/usr/share/factory/etc` (symlinks that escape `/etc`
   are made absolute) and `/etc` is left empty as the overlay mount point.
4. **Seal.** `mkfs.erofs` labels files from the SELinux policy, `veritysetup format` builds the hash tree,
   the root hash goes into the UKI command line.
5. **Boot chain.** Fedora's signed shim loads systemd-boot (signed with `keys/boot.key`), which boots the
   UKI (signed with the same key). `systemd-repart` packs ESP, verity and root into the disk image,
   using the root hash as the partition UUIDs the way the Discoverable Partitions Specification expects.

## How it boots

```
firmware -> shim -> systemd-boot -> UKI
  initrd: veritysetup (root hash from the cmdline) -> sysroot (erofs, read-only)
          systemd-repart -> adds root-B and the data partition on first boot
          myos-unlock-data -> LUKS2 key-file unlock as /dev/mapper/data
          sysroot-.etc.mount -> btrfs subvolume /etc at /sysroot/.etc
          myos-etc-prepare -> layer directories, SELinux labels on /etc layers and state subvolume roots
          sysroot-etc.mount -> overlay: lower /usr/share/factory/etc, upper /.etc/etc
  root:   var.mount, home.mount, srv.mount, efi.mount, then multi-user.target
```

State lives in four btrfs subvolumes of the LUKS data partition: `/var`, `/etc` (the overlay layers),
`/home`, `/srv`. A path nobody touched keeps following the image; a path this host changed lives in the
upper layer. `myos-relabel-state.service` runs `restorecon` once on first boot.

## Before real hardware

- The bootstrap LUKS key (`keys/data.key`) is inside the initrd, readable from the ESP. Add a passphrase or
  TPM2 keyslot with `systemd-cryptenroll`, then remove slot 0 with `cryptsetup luksKillSlot`.
- With Secure Boot on, enrol `boot.der` through MOK: `mokutil --import /efi/keys/boot.der`.
- SELinux is enforcing. `audit=1` on the command line shows denials.
- Multiple myos disks attached at once can collide on the `esp` and `data` partition labels.
- The first boot sets the root password from a credential (`passwd.hashed-password.root`) or prompts for it.
