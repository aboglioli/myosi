# myosi

Personal atomic, immutable Linux distribution built from raw mkosi + systemd primitives. Signed dm-verity erofs root, A/B sysupdate slots, signed sysexts for optional userspace features (kernel modules included), and an `/etc` assembled at boot as an overlay — verity-baked factory defaults underneath, a btrfs subvolume on the encrypted data-luks pool holding only what this host changed. Fedora 45 base. No bootc, no ostree, no rpm-ostree.

The base image is the same on every host. Hostname and local tweaks live in the overlay upper at `/.etc/etc` on `data-luks`; every path nobody touched shows through from the verity-baked `/usr/share/factory/etc` factory tree and therefore tracks the image across upgrades. Optional features are added per host by enabling signed sysexts on top of the base: **`desktop`, `devel`, `nvidia` and `nvidia-580xx`** today (`zfs` is paused until OpenZFS supports the image kernel). **`containers` and `virt` are currently baked into the base** via `mkosi.conf` `Profiles=`; their sysext artifacts are kept for the planned sysext-only transition but are redundant on today's fleet. Every kernel module shipped in a sysext is signed with `boot.key` so it passes `module.sig_enforce=1` at load.

**See the Design notes and Multi-disk storage runbook appendices below for full architecture, rationale, multi-disk patterns, and milestones.**

---

## Why a second OS?

`myos` (the sibling project) is a bootc/ostree image. It works. It's complex underneath: bootc + ostree + composefs + rpm-ostree all interacting. `myosi` rebuilds the same idea directly on top of upstream systemd primitives:

| Concern | myos (bootc) | myosi (mkosi) |
|---------|--------------|---------------|
| Image format | OCI container | signed disk image (raw) |
| Root integrity | composefs (fs-verity) | dm-verity over erofs (signed Merkle tree) |
| Atomic updates | `bootc upgrade` (OCI pull) | `systemd-sysupdate` (signed artifact pull) |
| `/etc` model | layered via ostree 3-way merge | overlayfs assembled pre-pivot: `lowerdir=/usr/share/factory/etc` (verity-baked), `upperdir=/.etc/etc` (btrfs subvol on `data-luks`) |
| Boot chain | shim → GRUB → BLS entries | shim → sd-boot → signed UKI |
| Per-host config | host-specific image variant | the `/etc` overlay upper on `data-luks` |
| Optional features | host-specific image variant | sysext merged into `/usr`; containers/virt currently baked into base |
| Distribution | GHCR registry | GitHub Releases (signed `.raw` files) |

Both will coexist for some time. `myos` continues to serve hosts. `myosi` is hardened in parallel and replaces hosts one-by-one when stable.

---

## Architecture at a glance

```
┌─────────────────────────────────────────────────────────────────┐
│  UEFI firmware                                                  │
│   └─ shim (MS-signed) ──── if SecureBoot on, validates next     │
│        └─ systemd-boot (signed with boot.key, accepted via MOK) │
│             └─ UKI (kernel + initramfs + cmdline + os-release,  │
│                     signed as one PE binary with boot.key)      │
│                  └─ initramfs:                                  │
│                       systemd-veritysetup → mount root (RO)     │
│                       systemd-repart → create/grow data-luks    │
│                       myosi-data-attach → unlock /dev/mapper/data│
│                                            + unlock data-N pool │
│                                            + btrfs device scan  │
│                       sysroot-.etc.mount → /sysroot/.etc       │
│                       myosi-etc-prepare  → mkdir + label layers │
│                       sysroot-etc.mount  → overlay onto /etc    │
│                       → switch_root                             │
│                  └─ real root systemd:                          │
│                       var.mount + home.mount + srv.mount        │
│                         (explicit units, btrfs subvols —        │
│                          not gpt-auto)                          │
│                       systemd-sysext → merge /usr extensions    │
└─────────────────────────────────────────────────────────────────┘
```

**Why repart runs in the initrd:** `systemd-repart.service` runs after `sysroot.mount` in the initrd, reads `/usr/lib/repart.d/*.conf` from the initrd cpio image, and creates missing partitions (root-B, verity-B, verity-sig-B, data-luks) or grows the existing data partition to fill the disk. The initrd repart definitions are copied from `mkosi.extra/usr/lib/repart.d/` via `ExtraTrees=`. Running repart in the initrd ensures that `/dev/mapper/data` has full capacity, and that the `/var` + `/etc` subvolumes exist on it, before `sysroot-.etc.mount` fires (in the initrd) and `var.mount` is auto-generated (in the main system) — no manual `cryptsetup resize` or `btrfs filesystem resize max` step needed on first boot.

**Why there is no `/etc/fstab` or `/etc/crypttab`:** The sealed erofs `/etc` is wiped after its factory contents are snapshotted to `/usr/share/factory/etc`, leaving an empty directory for `sysroot-etc.mount` to mount the overlay onto. Static crypttab/fstab would be wrong for multi-disk hosts (global PARTLABEL selection races with attached myosi disks) and cannot handle the `data-N` pool members. The initrd `myosi-data-attach` service discovers and unlocks the primary data partition + any `data-N` pool members directly; `sysroot-.etc.mount` + `myosi-etc-prepare.service` + `sysroot-etc.mount` assemble `/etc` before pivot; explicit `var.mount`, `home.mount`, and `srv.mount` units mount the sibling subvols in the main system (each with `BindsTo=dev-mapper-data.device`, `Options=defaults,noatime,compress=zstd:3,subvol=/<name>`).

**Partition layout (target disk after install — total ~12 GiB minimum):**
```
ESP                  vfat   2G       bootloader + UKIs (InstancesMax=2 → ~2× 256 MiB UKI today). No /boot partition — kernel lives inside each signed UKI on the ESP, sd-boot reads /EFI/Linux/*.efi directly. FAT required by UEFI.
root-a               erofs  5G        signed read-only root (slot A; fixed size for A/B parity)
root-a-verity        verity 64M       Merkle tree for root-a
root-a-verity-sig    cms    16K       signature of root hash
root-b / verity / sig             same triple (slot B; empty placeholder until first sysupdate, SplitName=- to skip in --split=yes)
data                 luks2+btrfs      grows to fill disk; /var, /home, /srv, /backups subvolumes
```

Slot sizes are pinned (`SizeMinBytes=SizeMaxBytes`) so systemd-repart's build and `--split=yes` passes agree on verity hash offsets — without that the verity-sig partition ends up empty and the build fails. 5G slots hold ~2.2 GiB of base root content today; `containers`/`virt` are already baked into that tree, and the headroom covers future growth without changing the partition layout.

**Image artifacts produced by `just build`** (every name carries the build `ARCH`, e.g. `x86-64` or `arm64`, set by `Output=%i_%v_%a` on every sub-image):
| Artifact | Purpose |
|----------|---------|
| `myosi_VERSION_ARCH.raw.zst` | Full disk image: ESP + signed root A+B + data |
| `myosi_VERSION_ARCH.efi` | Signed UKI for sysupdate to drop into ESP |
| `myosi_VERSION_ARCH_<ROOT_UUID>.root.raw.zst` | Signed root partition for sysupdate. The PartitionUUID embedded in the filename is the first 16 bytes of the dm-verity root hash (Discoverable Partitions Spec). Captured at apply time via the `@u` wildcard in `10-root.transfer`. Auto-renamed from the bare `myosi_VERSION_ARCH.root.raw.zst` by `scripts/stage-artifacts.sh` (invoked by both `just build` and CI after `mkosi build`). |
| `myosi_VERSION_ARCH_<VERITY_UUID>.verity.raw.zst` | Verity hash partition for sysupdate. UUID is the LAST 16 bytes of the root hash. Same `@u` mechanism. |
| `myosi_VERSION_ARCH.verity-sig.raw.zst` | Verity signature partition |
| `containers_VERSION_ARCH.raw` | Sysext: Podman, Distrobox, Compose, Skopeo, Incus + container-selinux baked into base policy. **Redundant today**: `mkosi.conf` also bakes the `containers` profile into the base; retained for the future sysext-only transition. |
| `desktop_VERSION_ARCH.raw` | Sysext: Niri, audio, apps, and qutebrowser as the primary browser — its QtWebEngine links the system ffmpeg, so this sysext also carries RPM Fusion's full `ffmpeg` (see the codec stack section). Lists no font packages — the user installs fonts into `~/.local/share/fonts` (`myenv install-fonts`); only GTK's dependency fonts come along as a fallback. `pipewire-alsa` installs its ALSA routing into `/etc/alsa/conf.d`, which a sysext cannot deliver, so `/usr/etc/alsa/conf.d` (also on ALSA's search path) links to it instead; without that, ALSA clients such as `arecord` or Voxtype bypass PipeWire and fail to capture on `default`. |
| `virt_VERSION_ARCH.raw` | Sysext: libvirt, qemu, vfio, virt-manager. **Redundant today**: `mkosi.conf` also bakes the `virt` profile into the base; retained for the future sysext-only transition. |
| `nvidia_VERSION_ARCH.raw` | Sysext: NVIDIA `current` (595.x open kernel modules, Turing+ — RTX 16xx/20xx/30xx/40xx/50xx). All `nvidia*.ko` signed with `boot.key`. Ships `prime-run` for PRIME render offload on hybrid laptops. |
| `nvidia-580xx_VERSION_ARCH.raw` | Sysext: NVIDIA `580xx` legacy proprietary modules (Maxwell / Pascal / Volta — GTX 9xx/10xx, Titan V). All `nvidia*.ko` signed with `boot.key`. Ships `prime-run` for PRIME render offload on hybrid laptops. |
| `devel_VERSION_ARCH.raw` | Sysext: native build toolchain — gcc, gcc-c++, binutils, glibc-devel, make, cmake, ninja, autotools, plus the `-devel` packages (headers + unversioned `*.so` symlinks) for the libraries native builds usually link: zlib, openssl, zstd, lz4, curl, sasl, sqlite, libffi, systemd. No language runtimes — those are mise's job. |
| `zfs_VERSION_ARCH.raw` | Sysext: OpenZFS (`zfs-2.4.2` today) — `zfs.ko` + `spl.ko` signed with `boot.key`, plus userspace (`zfs`, `zpool`, `zed`, libraries, `zfs-dracut`, `python3-pyzfs`). Built from the upstream tarball, no RPMFusion / zfsonlinux.org repo dependency. |

Each `*_VERSION_ARCH.raw` sysext carries verity + signature partitions. Every kernel module shipped in those sysexts is signed against `boot.key` so `module.sig_enforce=1` in the UKI cmdline accepts them when the kernel `.platform` keyring has `boot.crt` enrolled (UEFI db on qemu, MOK on hardware).

Boot trust uses `keys/boot.crt` enrolled as a MOK so shim accepts sd-boot and the UKI. Image trust uses `keys/image.crt`, enrolled into UEFI db (qemu via OVMF_VARS) or as a MOK (hardware) so the kernel `.platform` keyring contains it at init — dm-verity and sysexts validate signatures directly against `.platform`.

---

## Repository layout

```
myosi/
├── README.md                # this file (all install + design docs inline)
├── mkosi.conf               # main image (base) config
├── mkosi.conf.d/            # auto-generated package + ID conf drop-ins
├── mkosi.images/            # sub-image definitions
│   ├── base-tree/           # shared base for sysext BaseTrees=
│   ├── initrd/             # custom initrd extension (Include=mkosi-initrd)
│   ├── desktop/             # Niri sysext
│   ├── virt/                # libvirt/qemu/vfio sysext
│   ├── containers/          # podman/distrobox/compose/skopeo/incus sysext
│   ├── devel/               # native build toolchain sysext (gcc, cmake, -devel)
│   ├── nvidia/              # 595.x driver sysext (Turing+, open kmod)
│   ├── nvidia-580xx/        # 580.x driver sysext (Pascal/Maxwell/Volta, proprietary)
│   └── zfs/                 # OpenZFS sysext (built from upstream tarball)
├── mkosi.shared/            # shared sub-image config + build helpers
│   ├── sysext.conf          # symlinked as mkosi.conf.d/00-shared.conf in each sysext
│   ├── sysext-build.sh      # atoms: stage_sysext_policy, strip_to_sysext_layout
│   ├── kmod-build.sh        # generic out-of-tree kmod helpers
│   ├── nvidia-build.sh      # NVIDIA-specific: rpmbuild kmod, sign with boot.key, modprobe.d
│   └── zfs-build.sh         # OpenZFS-specific: tarball → SRPM → rpmbuild → sign
├── mkosi.extra/             # files copied verbatim into the image
│   ├── etc/                 # /etc baseline -> snapshotted to /usr/share/factory/etc (the overlay lower)
│   └── usr/                 # /usr baseline (sysctl.d, udev rules, sysupdate, libexec, ...)
├── mkosi.profiles/          # containers/desktop/virt: Packages= + mkosi.extra, shared by
│                              the baked --profile= build and the sysext of the same name
├── mkosi.sandbox/           # build-time-only dnf config + third-party repo files
│                              (RPM Fusion, COPR, Cisco openh264, nvidia-container-toolkit);
│                              never deployed into the image
├── mkosi.repart/            # build-time partition defs (4: ESP + root-A + verity-A + verity-sig-A) — mkosi auto-discovers
├── mkosi.extra/usr/lib/repart.d/ # runtime/first-boot expansion layout (8 partitions: build set + root-B + verity-B + verity-sig-B + data-luks)
├── mkosi.postinst           # main-image postinst: SELinux module, signing certs to
│                              /usr/share/myosi/keys + /efi/keys, LUKS key to /usr only
├── mkosi.finalize           # snapshots /etc to /usr/share/factory/etc, then wipes /etc
├── mkosi.version            # resolves the calver ImageVersion (counter cache, 300s TTL)
├── mkosi.local.conf.example # template for untracked host/build overrides
├── keys/                    # signing key staging directory (gitignored key material)
├── scripts/                 # host-side build/CI helpers: generate-keys, generate-bootstrap-key,
│                              decode-keys, stage-artifacts, sysupdate-manifest,
│                              vm-boot-test + vm-test-assertions
├── .github/workflows/       # build.yml (release) + vm-test.yml (first-boot test)
└── justfile                 # all developer + operator commands
```

---

## Runtime layout + invariants (read this first)

This section captures the load-bearing paths, ordering rules, and
known footguns that drove the recent round of fixes. It deliberately
stays generic — the canonical implementation lives in the source
files referenced; this is the operator/contributor map.

### Where things live

| Path | Purpose | Owner / mutability |
|------|---------|---------------------|
| `/usr` | Verity-erofs root (signed, dm-verity protected). Sysexts merge on top via overlayfs at boot. | Read-only at runtime. Updated atomically by `sysupdate` swapping the A/B slot. |
| `/usr/share/myosi/` | All myosi-shipped data: signing keys, version metadata, baseline sysext images, baked SSH keys (if provided). Verity-immutable. | Image-coupled. Changes atomically with each image upgrade. |
| `/usr/share/myosi/extensions/` | Baseline sysext `.raw` files that ship inside the image (none currently; infrastructure kept for future baselines). NOT a path systemd-sysext discovers from — see below. | Image-coupled. |
| `/usr/lib/extensions/` | Documented by systemd as a sysext location but in practice systemd-sysext does NOT scan it for discovery on F44 / systemd 259. Do not bake new sysexts here. | (avoid) |
| `/etc` | overlayfs, assembled pre-pivot by three initrd units. Not a stored filesystem — it is the union of the two rows below. | Operator-mutable. |
| `/usr/share/factory/etc/` | **The overlay lower.** The verity-baked factory `/etc` tree; `mkosi.finalize` snapshots the build-settled `/etc` here then wipes the sealed-root `/etc` mountpoint. Rotates atomically with the image, so any path this host has not touched follows the image across upgrades. | Image-coupled. |
| `/.etc/etc` | **The overlay upper** — inside the `/etc` btrfs subvolume on `data-luks`, mounted at `/.etc`. Contains exactly what this host changed: modified files, host-only files, and 0:0 character devices where a factory file was deleted. `myosi etc-list` reads it. | Operator-mutable. |
| `/.etc/.work` | overlayfs workdir. Must be a sibling of the upper inside the same subvolume — see the `/etc` overlay section for the kernel rules that force this. | Internal. |
| `/var/lib/myosi/extensions/` | Versioned sysext store, filled by sysupdate (`InstancesMax=2`: current + previous generation). NOT a sysext discovery path. | sysupdate-managed. |
| `/var/lib/extensions/` | The discovery path systemd-sysext actually scans. `sysext-select` links exactly ONE version per sysext here (from the store or the baked baselines) — the one matching the booted `IMAGE_VERSION`. Operator-dropped regular files override selection for their sysext name. | Selector-managed + operator-mutable. |
| `/etc/extensions/`, `/run/extensions/` | Additional sysext discovery paths (rare). | Operator-mutable. |
| `/srv`, `/mnt` → `var/mnt` | `/srv` is a dedicated btrfs subvolume from `data-luks`; `/mnt` is symlinked into writable `/var`. | `/srv` and `/mnt` targets are operator-mutable. |
| `/mnt/backups` → `/var/mnt/backups` | Dedicated btrfs subvolume from `data-luks`, mounted **only on demand** by `var-mnt-backups.mount`. Absent from the mount table until an operator starts it. | Operator-mutable, unmounted by default. |
| `/var/lib/machines/` | Per-machine btrfs subvolumes for `systemd-nspawn` containers managed by `machinectl`. | Operator-mutable. |
| `/usr/libexec/myosi/` | Shipped helper scripts (`sysext-modules-refresh`, `sysext-select`, `sysext-wants`, `user-provision`, `user-sweep`, `power-tune`, `install`, `lib.sh`). | Image-coupled. |

### On-demand mounts: the `backups` subvolume

`/var`, `/etc`, `/home` and `/srv` mount at boot from `50-myosi.preset`.
`backups` is the exception: `var-mnt-backups.mount` ships **without an
`[Install]` section** and is not in the preset, so nothing links it and
nothing pulls it in. `systemctl enable` on it fails — *"no installation
config"* — so the absence is enforced by unit shape, not convention.

```bash
sudo systemctl start var-mnt-backups.mount    # mount   (/mnt/backups)
sudo systemctl stop  var-mnt-backups.mount    # unmount
```

Why a unit rather than an `fstab` line or a remembered `mount -o ...`: the
options live in one reviewed place (`noatime`, `compress=zstd:3` matching the
siblings, and `nodev,nosuid,noexec` because an archive volume is data), and a
filesystem that is not mounted cannot be encrypted by ransomware running as
the user or emptied by a mistyped `rm -rf`.

The unit is named for the **canonical** path: `/mnt` is a symlink to
`var/mnt`, and systemd refuses a `Where=` reached through a symlink, so
`mnt-backups.mount` would never load. `systemd-repart` creates the subvolume
at install time (`90-data.conf`) because it only does so under
`FactoryReset=yes`. No `.automount` companion — a stray `ls /mnt/backups`
would mount it and defeat the point.

### systemd-sysext discovery, multi-version merge, and baselines

`systemd-sysext` on Fedora 44 / systemd 259 scans these paths for `.raw`
images in this order: `/etc/extensions/`, `/run/extensions/`,
`/var/lib/extensions/`, plus `/.extra/sysext/` in the initrd. **It
does NOT scan `/usr/lib/extensions/` or `/usr/share/myosi/extensions/`.**
Empirical observation, not documentation.

It also does NOT auto-select the latest version when multiple raws of
the same logical sysext are present. ALL of them get merged in
overlay order. Version arbitration is `sysupdate`'s job — sysext
itself just unions whatever it finds. So letting stale `name_V1.raw`
sit alongside `name_V2.raw` in the discovery dir means the merged
`/usr` has overlapping contents from both layers, with hard-to-predict
precedence.

myosi handles this with a store + selector model:

1. **Image-baked baselines** live at `/usr/share/myosi/extensions/`
   (verity-immutable, atomic swap on image upgrade).
2. **The sysupdate store** at `/var/lib/myosi/extensions/` holds
   VERSIONED raws (`<name>_<VER>_<ARCH>.raw`, `InstancesMax=2` — the
   current and the staged/previous generation side by side). Both dirs
   are outside sysext's scan paths on purpose.
3. **`sysext-select`** runs as `ExecStartPre=` of
   `systemd-sysext.service` on every boot and every `systemd-sysext
   refresh`. Per sysext name it links exactly ONE raw into
   `/var/lib/extensions/`: the version matching the booted image's
   `IMAGE_VERSION`, falling back to the newest present (with a journal
   warning). Stale managed symlinks are pruned.
4. **Operator-dropped regular files** in `/var/lib/extensions/` are
   never touched and suppress selection for that sysext name.

This is what makes sysext updates A/B-shaped: sysupdate stages the new
generation's raws next to the current ones, the reboot into the new
root slot selects the new sysexts, and a rollback (sd-boot menu or
boot-counting) into the old slot re-selects the old sysexts — kernel
modules always match the booted kernel.

### Sysext layer order shadows files, not just packages

The merged `/usr` is one overlayfs whose lowerdirs are the enabled
sysexts **sorted by name**, with the verity root last:

```
lowerdir=/run/systemd/sysext/meta/usr
        :/run/systemd/sysext/extensions/nvidia_<VER>_<ARCH>/usr
        :/run/systemd/sysext/extensions/desktop_<VER>_<ARCH>/usr
        :/usr
```

Earlier entries win. Nothing about that order is semantic — `nvidia`
sits above `desktop` because "n" sorts after "d". So whenever two
sysexts carry the same path, the alphabetically later name silently
decides which file the whole system sees, and `st_dev` is the only way
to tell them apart at runtime:

```bash
stat -c '%D %n' /usr/lib64/libavcodec.so.62 /usr/bin/ffmpeg
```

This bit us with codecs. Every sysext is built over the same
`base-tree`, so any build-time dependency chain that pulls a Fedora
package into a *second* sysext creates a duplicate — usually harmless,
because both resolve to the same Fedora build. It stops being harmless
the moment one sysext deliberately replaces a Fedora package: see the
next section.

### The codec stack: full ffmpeg, and why it needs guarding

Fedora's `ffmpeg-free` / `libav*-free` are built with an explicit
`--enable-decoder=` allowlist that omits `h264` and `hevc`, and the
base image's `noopenh264` is, by its own summary, a *"Fake
implementation of the OpenH264 library"*. Two image-side decisions undo
that:

- **base** ships Cisco's real `openh264` (repo file in
  `mkosi.sandbox/`), which `Obsoletes: noopenh264`. Narrow but real:
  `libQt6WebEngineCore.so` imports `WelsCreateSVCEncoder` /
  `WelsDestroySVCEncoder` and none of the decoder entry points, so
  openh264 is the browser's **WebRTC H.264 encoder** and nothing else —
  playback decoding is `libavcodec`'s native `h264` throughout.
- **desktop** swaps `ffmpeg-free` for RPM Fusion's `ffmpeg` in its
  `mkosi.postinst` — `--allowerasing`, because both Provide `ffmpeg`
  and `Packages=` has no per-package erase.

This matters far beyond the `ffmpeg` CLI: Fedora's `qt6-qtwebengine`
links the **system** `libavcodec.so.62` / `libavformat.so.62` /
`libavutil.so.60`, so a QtWebEngine browser's H.264 and AAC support is
exactly whatever `libavcodec` the merged `/usr` resolves to. Chromium-based
engines report the loss as "unsupported browser" on video sites, which
reads like a user-agent problem and is not one.

The trap: `nvidia-settings` pulls in GTK, and with it `libheif`,
`libchromaprint` and localsearch's `libextract-libav.so` — all real
`NEEDED` consumers of `libavcodec` / `libavformat` / `libavutil` /
`libswresample`. The **nvidia** sysext therefore acquires its own
`-free` copies, and by the layer rule above those shadowed the desktop
sysext's RPM Fusion ones. The visible state was a mixed stack:
`/usr/bin/ffmpeg`, `libavfilter`, `libswscale` from `desktop`;
`libavcodec` from `nvidia`; no H.264 or HEVC decoder anywhere.

Two guards now make that loud instead of silent:

- `swap_buildroot_ffmpeg_free` (in `mkosi.shared/sysext-build.sh`, run
  from `sysext_finalize`) replaces Fedora's `-free` ffmpeg with RPM
  Fusion's `ffmpeg-libs` in **any** sysext that ends up with it, and
  fails the build if one survives. It swaps rather than removes: a
  sysext enabled without `desktop` still needs a working `libavcodec`
  for whatever pulled it in.
- The desktop `mkosi.postinst` asserts `ffmpeg-libs` is installed after
  its swap. That package exists only in RPM Fusion, so its presence
  proves the swap did not quietly resolve back to Fedora — which it
  would, without noise, whenever a mirror hiccup trips
  `skip_if_unavailable=True` in `mkosi.sandbox/etc/yum.repos.d/`.

To check a running host:

```bash
ffmpeg -hide_banner -h decoder=hevc   # must NOT say "no decoders ... available"
ffmpeg -hide_banner -decoders | grep -w h264
```

In qutebrowser, `qute://version` and `chrome://gpu` report the
QtWebEngine/Chromium build and whether rasterisation, WebGL and video
decode are hardware accelerated.

qutebrowser costs the desktop sysext about **440 MB installed**, 291 MB
of which is `qt6-qtwebengine` — the largest single entry in the desktop
package set. Twitch may still serve an "unsupported browser" page after
the codecs are fixed, because it allowlists user agents; that is a
per-site `content.headers.user_agent` override in the user's own
`~/.config/qutebrowser/config.py`, not an image concern.

`qt6-qtwebengine-devtools` rides along because Fedora packages
`qtwebengine_devtools_resources.pak` separately from the engine, and
qutebrowser's `:devtools` (`wi`) refuses to open without it — the
inspector reports "QtWebEngine devtools resources not found" instead of
falling back to anything. Remote debugging over
`qt.args = ["remote-debugging-port=..."]` works either way, since the
attaching browser brings its own frontend.

### Kernel-module sysexts + the depmod overlay

Kmod-shipping sysexts (`nvidia`, `nvidia-580xx`, `zfs`) deliver
`.ko` files at `/usr/lib/modules/<KVER>/extra/<sysext>/`. mkosi's
sysext sealer **strips** `modules.dep`, `modules.alias`, etc. from
each sysext at build time because those files also exist in
`kernel-modules-core` in the base; without that strip every sysext
overlay would shadow the base index with its own partial copy and
modprobe would only find that sysext's modules.

The host-side counterpart is `/usr/libexec/myosi/sysext-modules-refresh`:

1. Stack a tmpfs overlay on `/usr/lib/modules/<KVER>/`.
2. Run `depmod -a` in the overlay so the regenerated indices cover
   every merged sysext's kmod tree.
3. **In the same process**, walk every `modules-load.d/*.conf` entry
   from `/etc`, `/run`, and `/usr/lib` (de-duplicated by basename,
   matching systemd-modules-load priority) and call `modprobe`
   directly.

Why modprobe runs inside sysext-modules-refresh instead of being deferred to
`systemd-modules-load.service`: when a *separate* process spawns
immediately after `depmod -a` writes the new `modules.dep`, libkmod's
initial scan can race against tmpfs-overlay dentry-cache
invalidation. Observed on real boots as
`systemd-modules-load: Failed to find module 'nvidia_drm'`
followed by a working `modprobe nvidia_drm` at the shell seconds
later — same kernel, same overlay, same indices. Loading from the
same shell that just finished `depmod` is race-free.

### The /etc overlay

`/etc` is not stored anywhere. It is assembled before the pivot from two
directories:

```
lowerdir  /usr/share/factory/etc   the image's defaults, verity-baked
upperdir  /.etc/etc                what this host changed
workdir   /.etc/.work              overlayfs scratch space
```

`/.etc` is the `/etc` btrfs subvolume on `data-luks` — the same subvolume
as before, holding the two overlay layers instead of `/etc` itself. Its
mountpoint is a dot-prefixed empty directory baked into the sealed image
by `postinst-common.sh`, because the runtime root is read-only erofs and
nothing can create it at boot.

The consequence that matters: **a path nobody touched keeps following the
image.** New factory files appear on upgrade, changed defaults apply. A
path this host *has* touched is copied up into `/.etc/etc` and stays
yours. So the upper is the complete, exact list of local changes —
`myosi etc-list` reads it directly, with nothing to diff and nothing to
remember after an upgrade.

**Three units, no new scripts.** Assembling `/etc` is entirely declarative:

| Unit | Does |
|---|---|
| `sysroot-.etc.mount` | mounts `subvol=/etc` at `/sysroot/.etc` |
| `myosi-etc-prepare.service` | `mkdir` the two layer dirs, stamp `etc_t` on both |
| `sysroot-etc.mount` | mounts the overlay onto `/sysroot/etc` |

The middle one is three `ExecStart=` lines, not a shell script. Its
labelling step is not optional: overlayfs takes the merged `/etc`'s own
directory label from the upperdir, and files *created* in `/etc` inherit
from it. With an unlabeled upper, `/etc` comes up `unlabeled_t` and
everything first written at runtime — machine-id, ssh host keys,
NetworkManager connections — lands `unlabeled_t` under enforcing. Both
outcomes were checked by mounting the overlay each way. Stamping before
the mount also avoids the first-boot relabel race described below.

**Why the initrd.** PID 1 reads `/etc/selinux/config` and
`/etc/systemd/system.conf` synchronously at startup, so no unit in the
real system can mount over `/etc` in time. myosi's two-stage boot already
provides a pre-PID-1 window; the sibling `mybox` project has to ship a
PID 1 `preinit` shim for exactly this reason.

**Why the subvolume root is not the upperdir.** Two kernel rules, both
verified, both load-bearing:

1. `workdir` and `upperdir` must live under the **same mount**, or
   `mount(2)` returns `EINVAL`.
2. On btrfs they must live in the **same subvolume**. Different
   subvolumes under one mount pass the mount check and then fail *every
   copy-up* with `EXDEV` — a clean mount that breaks at the first write
   to a factory file, which is the worst possible failure shape.

Neither may contain the other. So the upper has to be a child of the
mounted subvolume with the workdir as its sibling, which is why the
subvolume mounts at `/.etc` and the layers sit inside it.

**Why this is not the overlay that was retired.** The earlier attempt put
the upper at `/var/etc`, which forced `/var` to mount before `/etc`
(impossible — `var.mount` is read from `/etc`), left PID 1 holding the
overlay open so `var.mount` logged FAILED at shutdown, and cached the
upper's SELinux context before the first-boot relabel could fix it. The
current shape avoids all three: `/var` is not involved; neither mount is
owned by a unit in the real system (both are inherited across the pivot
and adopted from `/proc/self/mountinfo`, exactly as `/etc` already was),
so systemd never tries to stop them and `systemd-shutdown` handles them
in its final pass; and `etc_t` is stamped before the overlay mounts, with
no first-boot relabel in the picture at all.

**Sharp edges:**

- Copy-up is per-file and permanent until reset. A daemon that rewrites a
  factory file for its own reasons pins that file's content even if the
  bytes are unchanged. `myosi etc-prune` finds those.
- Deleting a factory file leaves a whiteout, and `rm -rf` on a factory
  directory sets `trusted.overlay.opaque` — the whole factory subtree
  stays hidden even if the image later adds files to it.
- **The upper of a mounted overlay should not be edited.** The kernel
  makes no promise about the view until the overlay is re-established,
  and only the initrd can re-establish `/etc`. `myosi etc-reset` and
  `etc-prune` therefore both end with "reboot to apply".
- `confext` is still dormant, and now overlaps more directly: a confext
  layer would stack its own overlay over this one and shadow operator
  writes. Reconciling the two still needs a design pass.

### Boot path summary

```
firmware → shim → systemd-boot → UKI (signed; kernel + initrd + cmdline + os-release)
   initrd: systemd-veritysetup → mount root RO
           systemd-repart → create missing partitions + grow data-luks to fill disk
                          + create /var and /etc subvolumes inside data-luks btrfs
           myosi-data-attach → find Type=var on same disk as root, unlock as /dev/mapper/data
                              + unlock any data-N pool members from any disk
                              + btrfs device scan to register all pool members
           sysroot-.etc.mount    → /sysroot/.etc (btrfs subvol=/etc)
           myosi-etc-prepare     → mkdir /.etc/{etc,.work}, stamp etc_t
           sysroot-etc.mount     → overlay onto /sysroot/etc
                                   lower=/usr/share/factory/etc
                                   upper=/.etc/etc  work=/.etc/.work
           → switch_root
   real root: var.mount + home.mount + srv.mount (explicit units, all
                BindsTo=dev-mapper-data.device, Before=local-fs.target)
              systemd-sysext → merge /usr extensions
```

### Modern-kernel sysctl + module ordering

`/usr/lib/sysctl.d/50-myosi-performance.conf` is tuned for current
kernels (EEVDF-era):

- **Removed knobs are NOT shipped.** `kernel.sched_latency_ns`,
  `sched_min_granularity_ns`, `sched_wakeup_granularity_ns` are gone
  in Linux 6.6+. `kernel.unprivileged_userns_clone` is gone in 5.10+.
  Listing them produces `No such file or directory` errors at every
  boot.
- **`nf_conntrack_max` requires the module loaded first.** Without a
  paired `modules-load.d` entry the sysctl path doesn't exist when
  sysctl runs and the line silently fails. `50-myosi-conntrack.conf`
  loads `nf_conntrack` early to fix this.
- Tuning otherwise tracks Bazzite / CachyOS / Nobara defaults for
  desktop + gaming + container workloads (zRAM-friendly swappiness,
  BBR, TFO, bufferbloat caps).

### Sysext-introduced group memberships

Groups owned by sysext-shipped packages (`libvirt` from libvirt-daemon,
`incus-admin` from incus) are **NOT pre-declared in base** and **NOT
listed in the base homed credential's `memberOf`**. The base sysusers
file and homed record only carry groups that always exist on a base
host (`wheel`, `video`, `render`, `input`, `kvm`).

How sysext-introduced groups get the default user added (fully
decoupled — no base-image edits needed when adding a new sysext):

1. The sysext's own RPM ships a `sysusers.d` entry that creates the
   group (e.g. Fedora's libvirt-daemon ships
   `/usr/lib/sysusers.d/libvirt.conf` with `g libvirt -`). When the
   sysext merges, `systemd-sysext.service` ExecStartPost re-runs
   `systemd-sysusers` which processes that file and creates the
   group on the host.

2. The sysext ALSO ships a one-line drop-in at
   `/usr/share/myosi/user-groups.d/<sysext>.conf` listing the group
   names the default user should join when this sysext is active.
   Example from the virt sysext:
   ```
   # virt sysext: user runs virsh / virt-install
   libvirt
   ```
   This file lives ONLY in the sysext's payload — present in `/usr`
   when merged, absent otherwise. The base image ships nothing in
   this directory.

3. `/usr/libexec/myosi/user-provision` (phase 2) reads every
   `*.conf` in that drop-in directory, dedups the requested group
   names, and for each one currently present in NSS calls
   `gpasswd -a <user> <group>`. The membership lands in
   `/etc/group` (persistent btrfs subvol on data-luks) and
   is picked up at next login. When the instance name doesn't own the
   record's UID, the guard retargets binding to the user that actually
   does — so a host that created its own primary user still gets bound.

4. The binder runs at two trigger points: at boot via
   `myosi-users.service` (ordered After=systemd-homed.service so the
   varlink interface is up) AND
   from `refresh_sysext` in `lib.sh` (after every live
   `systemd-sysext refresh`, which starts every **enabled** instance —
   it must not hardcode one, or it would materialize a user on a host
   that deliberately never enabled the unit).

   **The unit is enabled the first time you run `myosi user-create`** —
   see [Post-installation](#post-installation). Until then, sysext group
   drop-ins are installed but never bound to anyone.

Adding a new feature that needs the default user in a new group is
a one-step change: ship `/usr/share/myosi/user-groups.d/<name>.conf`
in `mkosi.profiles/<name>/mkosi.extra/`. The matching
`mkosi.images/<name>/mkosi.conf` already pulls the profile's tree
via `ExtraTrees=../../mkosi.profiles/<name>/mkosi.extra:/`, so the
snippet ships in both the profile-baked and standalone-sysext build
paths from a single source. Base image untouched.

Trade-off:

- Base hosts have a clean group set — no dangling references to
  packages that aren't installed.
- Enabling a sysext automatically adds the user to its groups at
  the next refresh (or boot), no operator intervention.
- Disabling a sysext doesn't strip stale `/etc/group` entries — the
  membership stays until manually pruned, which is harmless (the
  group itself is gone, no enforcement happens).

### Generators run before every mount — nothing may point into `/home`

systemd runs unit generators at the very start of the boot transaction:
before `local-fs.target`, before any `.mount` unit, and long before
`systemd-homed` has activated anybody's home. Whatever a generator reads
must already be there — on myosi the verity root or the `/etc` subvol
(mounted in the initrd), never `/home`, `/srv` or `/var`.

The failure is silent, which is what makes it a footgun. A symlink from a
generator input directory into a home directory does not resolve at
generator time, and the unit it should have produced never exists:

```
quadlet-generator[1341]: error loading "/etc/containers/systemd/foo.container",
                         open ...: no such file or directory
```

`systemctl status foo.service` then reports **`Unit foo.service could not
be found`** — not a failed unit, no unit at all. The usual "cure" is a
manual `daemon-reload` after login, because by then the home is mounted;
that is the symptom, not a fix.

- Install system quadlets into `/etc/containers/systemd/` as **real files**
  (`install -m0644`), never symlinks into a tree under `/home`.
- Same for any generator input: `.container`/`.network`/`.volume` files,
  `/etc/systemd/system-generators`, fstab fragments.
- No unlock mechanism changes this — TPM2 on the disk, an unlocked homed
  home, `enable-linger`: generators precede mounting entirely. (And homed
  has no TPM2 support; see the homed section.)
- For *user*-scope quadlets the sibling rule already applies: keep their
  data outside the encrypted home (`/srv/users`,
  `/var/lib/containers/users`).

Run the generator by hand to see exactly what systemd would get, including
the `*.target.wants/` symlinks that decide whether a unit starts at boot:

```bash
sudo /usr/lib/systemd/system-generators/podman-system-generator /tmp/g /tmp/g /tmp/g
find /tmp/g
```

### Containers on the LAN need `netavark-dhcp-proxy.socket`

A macvlan or ipvlan container — one meant to be its own host on the LAN
rather than sit behind podman's NAT — gets its address from
`netavark-dhcp-proxy`, a socket-activated helper listening on
`/run/podman/nv-proxy.sock`. Without it the container never starts:

```
netavark: unable to obtain lease: socket "/run/podman/nv-proxy.sock":
          No such file or directory, is the netavark-dhcp-proxy.socket unit enabled?
```

The containers profile now `Upholds=` it alongside `podman.socket` and
`incus.socket`. Previously it was left to a manual `systemctl enable` per
host, which left the only record of it in that host's `/etc` overlay
upper — undeclared, missing on a fresh install, and silently dropped by
an `/etc` factory reset.

**The error message can lie, and this is worth knowing before you chase
it.** Unlinking a unix socket's path does not close the file descriptor
systemd is listening on. If anything removes `/run/podman/nv-proxy.sock`
while the unit is up, systemd keeps reporting the unit perfectly healthy —

```
is-enabled: enabled    is-active: active    SubState: listening
Listen:     /run/podman/nv-proxy.sock (Stream)
```

— while the path is simply gone and every netavark DHCP request gets
`ENOENT`. So the error tells you to check whether the unit is enabled,
you check, it *is* enabled, and you are no wiser.

The two states disagree in both directions, so check them together rather
than trusting either alone — `systemctl stop` leaves the socket file on
disk, so a present file does not mean anything is listening:

```bash
systemctl is-active netavark-dhcp-proxy.socket && test -S /run/podman/nv-proxy.sock \
  || sudo systemctl restart netavark-dhcp-proxy.socket
```

Observed once on a running host; the culprit was not identified. Ruled
out by testing: the boot-time `D! /run/podman` line in podman's
`tmpfiles.d` (it runs before the socket unit starts), the proxy's own
idle exit (`-a 30`; the socket survives it), `RuntimeDirectory=` cleanup
(no podman unit declares one), and `podman system refresh` (forced one
by clearing `/run/libpod/alive`; the socket survived). Restarting the
socket unit is the fix whenever it happens.

### Versioned artifact paths

| Where | Convention |
|---|---|
| `/usr/share/myosi/version` | Image metadata (name, version, build date, git commit, Fedora release, kernel uname). NOT a bootc reference — myosi assembles from RPMs directly. |
| `/efi/EFI/Linux/myosi_<VER>_<ARCH>.efi` | UKIs. `InstancesMax=2` keeps two on the ESP for rollback. |
| `/var/lib/myosi/extensions/<name>_<VER>_<ARCH>.raw` | versioned sysext store (sysupdate target, current + previous generation). |
| `/var/lib/extensions/<name>_<VER>_<ARCH>.raw` | sysext discovery — a `sysext-select`-managed symlink into the store/baselines, or an operator-installed regular file. |

### Enabling units without presets: `Wants=`, not `Upholds=`

Sysexts never run `systemctl preset-all` (only the main image's postinst
does), and `/etc` enable symlinks do not survive an image rebuild — so a package's `[Install] WantedBy=` is
inert. The stand-in is a target drop-in under `/usr` (rides the sysext,
applies fleet-wide, needs no writable `/etc`):

```ini
# /usr/lib/systemd/system/multi-user.target.d/50-myosi-<feature>.conf
[Unit]
Wants=some-thing.service
```

**Use `Wants=`.** `Upholds=` is not a stronger `Wants=` — it is a
*continuous assertion* ("keep this unit active as long as I am"),
re-evaluated every time the unit goes inactive, whereas `Wants=` is a
job queued once and never revisited. On the wrong unit that is an
infinite restart loop.

`Upholds=` is only correct for units that **stay active once started**:
`.socket` units, long-running daemons, `Type=oneshot` with
`RemainAfterExit=yes`. Two shapes end up inactive and therefore loop:

1. **`Type=oneshot`, `RemainAfterExit=no`** — returns to `inactive` the
   instant it *succeeds*, so success is itself the restart trigger.
2. **Any failable `Condition*=`** — a condition-skipped start leaves the
   unit `inactive`; `RemainAfterExit=yes` does not help, it only applies
   to a start that actually ran. A "self-gating" unit is therefore not a
   clean no-op under `Upholds=`, it is a busy-loop.

Both were live on a deployed host, same boot:

| Unit | Shape | Starts in 4.8 h |
|---|---|---|
| `nvidia-cdi-refresh.service` | oneshot, `RemainAfterExit=no` | 27,380 (84k journal lines) |
| `flatpak-setup.service` | `ConditionPathExists=!…/flatpak-setup.done` | ~29k condition-skips |

The journal signature — and it means the loop is *sustained*, not over
("too often recently" is pid1's own Upholds throttle; it never gives up):

```
<unit>: Unit needs to be started because active unit multi-user.target
upholds it, but not starting since we tried this too often recently.
Will retry later.
```

To see it yourself — scratch units in the *user* manager, no root:

```bash
printf '[Unit]\nDescription=probe\n[Service]\nType=oneshot\nRemainAfterExit=no\nExecStart=/usr/bin/logger -t looptest RAN\n' \
    > ~/.config/systemd/user/looptest-oneshot.service
printf '[Unit]\nWants=looptest-oneshot.service\n'    > ~/.config/systemd/user/looptest-w.target
printf '[Unit]\nUpholds=looptest-oneshot.service\n'  > ~/.config/systemd/user/looptest-u.target
systemctl --user daemon-reload

systemctl --user start looptest-w.target   # 1 run, then inactive, stays put
systemctl --user start looptest-u.target   # 10+ runs in 12 s, still retrying

journalctl -t looptest --no-pager | grep -c RAN
rm ~/.config/systemd/user/looptest-*; systemctl --user daemon-reload
```

**Ordering caveat.** `Wants=` carries no ordering, so a unit could in
principle run before a sysext-shipped binary exists and be
condition-skipped with nothing to retry it. It cannot happen here:
`systemd-sysext.service` is ordered at `sysinit.target`, which completes
before `multi-user.target` begins (~9 s of margin on metal). Where a
unit also ships a `.path` watcher, that is the designed recovery path
for a late merge or `systemd-sysext refresh` — which is why upstream
ships both a `.path` and a `.service` with `WantedBy=`. `Upholds=`
overrode that design rather than complementing it.

**Do not "fix" a loop by removing the start-rate limit.** `5`/`10s`
parks a looping unit in `failed` after two seconds — that is the
diagnosis, not the problem. Setting `StartLimitIntervalSec=0` on the
nvidia drop-in removed the only brake and turned a visible failure into
27k silent restarts. Need headroom for a real burst? Raise the burst,
keep the window bounded.

`bluetooth.service` needs more than a `Wants=`: D-Bus activates it as
`dbus-org.bluez.service`, a name that only exists through `[Install] Alias=`.
The desktop profile ships that alias as a symlink, and wants the service from
both `multi-user.target` (adapters present at boot) and `bluetooth.target`
(adapters that appear later).

The NVIDIA sleep helpers hang off `systemd-suspend`, `-hibernate` and
`-suspend-then-hibernate` rather than a target, so each sysext carries a drop-in
on those services. On `nvidia` (615) the driver saves VRAM through kernel suspend
notifiers and the helpers skip themselves via `ExecCondition=`. `nvidia-580xx`
(580) has no such notifiers, so `NVreg_PreserveVideoMemoryAllocations=1` depends
on them.

### PAM services from a sysext live in `/usr/lib/pam.d`

A package's `/etc/pam.d/<service>` is stripped with the rest of `/etc`, and
PAM answers a missing service with `other`, which is `pam_deny` here. Nothing
fails at build or boot: `swaylock` started normally and then rejected every
password without even asking for one. libpam also reads `/usr/lib/pam.d`, so
the desktop profile ships its service there.

### Service hygiene

A handful of small drop-ins exist because upstream defaults misfire
on this layout. Generic summary so you know what to look for:

- Flatpak app scopes stop within 10 s (desktop profile). A scope stop sends
  SIGTERM to every process in it at once, and Chromium/Electron apps under zypak
  (Chrome, Bitwarden, Teams…) then deadlock: the main process waits on a helper
  that died with it, and the scope sat out the whole 45 s stop timeout at every
  logout and shutdown (zypak#50, unfixed upstream). An `app-flatpak-.scope.d`
  drop-in sets `TimeoutStopSec=10s`, the workaround documented downstream (5 s
  there); such an app is killed after 10 s, apps that exit on SIGTERM are
  unaffected.
- `systemd-sysext.service` carries two drop-ins: `15-myosi-baseline-sync.conf`
  (ExecStartPre to materialize baselines) and `10-myosi-rerun-sysinit.conf`
  (ExecStartPost to re-run sysext-modules-refresh / sysusers / binfmt /
  sysctl / tmpfiles after a sysext merge so the sysext-shipped
  config drops are processed).
- `myosi-users.service` runs `/usr/libexec/myosi/user-sweep`, which calls
  `/usr/libexec/myosi/user-provision` for every record under
  `/etc/myosi/users/` and `/usr/share/myosi/users/`. It picks homed or
  classic per user, creates the account if it is missing, and binds the user
  to active sysext groups. See
  [Choosing a user storage mode](#choosing-a-user-storage-mode). Decoupled from `systemd-homed.service`
  ExecStartPost (Type=notify on homed used to mask provisioning
  failures because READY=1 fires before ExecStartPost runs). **No
  instance is enabled by default** — the image ships no interactive user
  (see [Post-installation](#post-installation)). `myosi user-create` writes
  the record and enables the unit, or a rebuilt image pre-bakes one by
  shipping `/usr/share/myosi/users/<name>.user` via `mkosi.local.conf`
  `ExtraTrees=` — the sweep picks it up with no symlink needed.
- `nvidia-cdi-refresh.service` ships `10-myosi-no-rate-limit.conf`
  (`StartLimitIntervalSec=10s` + `StartLimitBurst=20`) — its path watcher
  fires twice per `sysext-modules-refresh` run, so the default 5-in-10s
  limit produced spurious failures. The window stays bounded on purpose:
  the old `StartLimitIntervalSec=0` hid a 27k-restart `Upholds=` loop.
  See [Enabling units without presets](#enabling-units-without-presets-wants-not-upholds).
- `systemd-repart.service` carries `10-myosi.conf` whitelisting
  exit code 1 — the steady-state data partition has no upper size
  cap, so repart always exits 1 with "can't fit", which is fine.

### Postinst package operations go through `sysext_install`

A `mkosi.postinst` that ran `dnf5 --installroot=` by hand inherited none of
mkosi's settings, and every gap turned into a release problem:

- **Metadata.** mkosi syncs repository metadata **once** per build and every
  image's own dnf pass reuses that snapshot. A raw `dnf5` fetched its own from
  whichever mirror the metalink returned, and Fedora's `updates` keeps only the
  newest kernel. 2026.11.02.01 failed this way: base-tree resolved
  `kernel-7.2.14`, published five hours earlier, then `nvidia-580xx` landed on
  a mirror that did not have it yet (`No match for argument:
  kernel-devel-7.2.14-200.fc44.x86_64`). Any package that must match the base
  image is exposed to the same skew, not only the kernel.
- **Weak deps.** `WithRecommends=` (default false) only reached mkosi's own
  pass. The nvidia sysext's manual installs pulled Recommends:
  **2.7 G / 672 packages → 2.3 G / 483** once they stopped, dropping
  `samba-client-libs`, `tesseract-libs`, `osinfo-db`, `poppler`, `pipewire`,
  `intel-mediasdk` and `lpcnetfreedv`, a ham radio codec, none of it linked by
  anything in that sysext.
- **Repos and dnf.conf.** `SandboxTrees=` repos and `mkosi.sandbox`'s
  `dnf.conf` (retries, timeouts) had to be copied into the buildroot first.

`sysext_install` and `sysext_remove` in `mkosi.shared/sysext-build.sh` wrap
mkosi's own `mkosi-install` / `mkosi-remove` script helpers, which run mkosi's
dnf against the buildroot with all of the above: the shared metadata snapshot,
the sandbox repos and dnf.conf, `WithRecommends=` and `WithDocs=`. They add
`--nogpgcheck` because the kmod and zfs RPMs are built locally and unsigned.
Every sysext postinst uses them; extra dnf options still pass through
(`--allowerasing`, `--setopt=tsflags=nocrypto`).

Locally built RPMs go under `$SYSEXT_BUILD_DIR_REL`, never `/tmp`, `/run` or
`/var/tmp`. mkosi's dnf sandbox mounts over those three inside `/buildroot`, so
a path there is empty to dnf. 2026.11.05.01 built the nvidia kmod in
`/tmp/nvidia-build` and then failed with `Failed to access RPM`.

Two things this is **not** allowed to break, both measured rather than
assumed:

- **Codecs.** RPM Fusion's ffmpeg hard-`Requires` every codec library
  `libavcodec` links; its Recommends are optional runtime extras (tesseract
  for the `ocr` filter, libsmbclient for `smb://`). Installed both ways and
  diffed: 565 decoders, 235 encoders, 566 filters, 189 muxers, 366
  demuxers and 9 hwaccels **identical**, h264/hevc/aac/vp9/av1 all present.
- **Suspend on a dGPU laptop.** `xorg-x11-drv-nvidia-power` arrives only as
  a Recommends, and it ships `nvidia-suspend/resume/hibernate.service` plus
  the `nvidia-suspend-nofreeze.conf` drop-ins. `50-nvidia.conf` sets
  `NVreg_PreserveVideoMemoryAllocations=1`, which tells the driver to
  expect exactly those helpers — dropping them would leave the option set
  with nothing implementing it. It is now listed explicitly in
  `nvidia-build.sh`. `mesa-vulkan-drivers` is deliberately *not* re-added:
  the desktop profile lists it, and an nvidia-only host has no use for the
  Intel/AMD/panfrost/nouveau ICDs.

A `validate` job step enforces this mechanically: it fails on any `dnf`
or `dnf5` package operation (`install`, `remove`, `upgrade`, …) in the build
scripts. The mistake is invisible in review and only surfaces later, as a
failed release or an asset that no longer fits under GitHub's 2 GiB per-file
limit.

### Recent fixes (generic summary)

The above paths and ordering rules were each settled by a specific
fix in this development cycle. Quick index:

- Baseline sysext location moved from `/usr/lib/extensions/` to
  `/usr/share/myosi/extensions/` after observing that systemd-sysext
  does not discover from `/usr/lib/extensions/`. Symlink sync into
  `/var/lib/extensions/` replaces the discovery shortfall.
- Stale `/etc/extensions/*.raw` files from the earlier
  `/usr/share/factory/etc/extensions/` bake-in approach are an upgrade-time
  pitfall — operators on long-lived hosts may need to
  `rm -rf /etc/extensions/*.raw` once after upgrading past that
  change.
- `/etc` is an overlay again, but with the layers inside the `/etc`
  subvolume mounted at `/.etc` instead of at `/var/etc`. The three
  problems that killed the first attempt were all properties of the
  `/var` location, not of overlayfs: `/var` cannot mount before `/etc`,
  PID 1 pinned `var.mount` open at shutdown, and the upper's SELinux
  context was cached before the first-boot relabel. The current shape
  keeps `/var` out of the boot path, leaves both mounts unowned by any
  unit in the real system, and stamps `etc_t` before mounting. The
  plain-subvolume model it replaces froze `/etc` at first boot, which is
  how this fleet ended up without `/etc/myosi/users/`.
- `nvidia_drm` was silently absent at boot until kernel-module
  loading was pulled into the same shell process that runs
  `depmod -a`.
- `systemd-modules-load` is intentionally not called as an
  ExecStartPost fallback in the sysext drop-in. The duplicate
  invocations confused operators with spurious "Failed to find
  module" lines while `lsmod` showed the modules loaded.
- `/srv` is a dedicated btrfs subvolume from `data-luks`; `/mnt`
  remains a symlink into `/var` for operator-mounted filesystems.
- The `version` file no longer claims a bootc base image — myosi
  builds from RPMs via mkosi, not from an OCI base.
- homed's logout shrink of a LUKS home is controlled by
  `--auto-resize-mode`, **not** by `--luks-offline-discard`. The two are
  separate gates and an earlier round of this doc conflated them; setting
  only the discard flag left a 20 s+ minimize on every shutdown. See
  [the sizing policy](#3a1-user-management-with-systemd-homed).
- The LUKS bootstrap key is present in every **public** release artifact
  (verity root + initrd) and CI reuses one stable `MYOSI_DATA_KEY`. Any
  host that has not killed slot 0 is decryptable by anyone who obtains the
  disk. `mkosi.postinst` no longer copies it to `/efi`, and
  `myosi security-check` now reports whether the bootstrap key still opens
  `data-luks` (plus root password and dead `/etc` overrides). Treat a host
  as finalized only after that check passes.
- `mkosi.shared/postinst-common.sh` now regenerates `/etc/authselect` from
  the image's `authselect.conf` before the factory snapshot. Fedora's RPMs
  ship the generated tree from the *default* profile, so the factory
  `/etc/authselect/system-auth` used to lack `pam_systemd_home` even though
  the image declares `with-systemd-homed`; first boot fixed it only because
  `/var/lib/authselect/checksum` was absent. `authselect check`
  gates the build, and the build fails loudly if the generated PAM stack does not contain `pam_systemd_home`.
  Existing hosts with a stale `/var/lib/authselect/checksum` and an
  `/etc` upper still need the documented one-time checksum reset; the build
  fix only guarantees the factory tree.
- `myosi security-check` trusts the kernel keyring test the same way
  `extension-enable` does: `image.crt` in `.platform` (db-enrolled) or
  `.machine` (MOK-enrolled), matched by the CN of the shipped certificate.

---

## Installing to real hardware

### Step 1 — Build and flash

```bash
# Developer host
just build                       # see Quickstart for dev/full modes

# Flash USB installer — same install script handles USB and internal disk
just install /dev/sdX            # safety-checked dd of build/myosi_<calver>.raw
```

### Step 2 — First boot on target

Boot the target hardware from USB. From the live environment:

```bash
sudo just install /dev/nvme0n1   # writes the same image to the internal disk
```

First boot of the installed system runs:

- `systemd-repart` in the initrd creates and grows `data-luks` to fill the disk, formats it as LUKS2 + btrfs, creates `/var`, `/etc`, `/home`, `/srv` and `/backups` subvolumes (`FactoryReset=yes` + `Encrypt=key-file`)
- `myosi-data-attach.service` unlocks `/dev/mapper/data` (key-file first, then TPM2/passphrase fallback) + unlocks present `data-N` pool members + runs `btrfs device scan`. It does **not** mount anything
- `sysroot-.etc.mount`, `myosi-etc-prepare.service` and `sysroot-etc.mount` mount the `/etc` subvolume at `/sysroot/.etc`, create and label the overlay layers inside it, and mount the overlay onto `/sysroot/etc`, all before pivot (`/var`, `/home`, `/srv` mount post-pivot via the explicit `var.mount`, `home.mount`, `srv.mount` units — not gpt-auto). On a fresh host the upper is empty, so `/etc` **is** the factory tree — there is no first-boot seeding step
- `systemd-firstboot` (locale/timezone/etc pre-baked, no-op)

**No interactive user is created.** The image ships none on purpose — see
[Post-installation](#post-installation) for why and what to do next.

### Step 3 — Post-install runbook

Run these steps after the first successful boot. The base image is identical on every host; this section turns it into a usable machine by setting local credentials, growing mutable storage, enrolling trust anchors, and enabling host-specific extensions.

<a id="post-installation"></a>
#### 3a. Post-installation — create your user, then lock root

**The image ships no interactive user**, and it cannot ship one: `/home`
lives on the data-luks pool, which `systemd-repart` only creates on first
boot. `/usr/share/myosi/users/user.user.example` is a record template, not an
account. The single credential in the image is the console bootstrap:
**`root` / `changeme`**.

**Why no default user:** a public image would have to pick a generic name
(`user`), and **systemd 259 cannot rename a homed user** — there is no
`homectl rename`. The name is embedded in the signed user record, the
record filename, `homeDirectory`, the `/home/<name>.home` image, the inner
btrfs subvolume and label, the LUKS header's embedded identity, and the
blob dir. "Renaming" is really create-new → copy → delete-old, which needs
2× the space and re-encrypts everything. Cheap on day one, painful at 50 GB.
So you pick the real name once, here.

**Why a known root password is acceptable:** it is **console-only**. sshd is
`AuthenticationMethods publickey` with `PasswordAuthentication no` and
`PermitRootLogin prohibit-password`, so it grants nothing remotely — an
attacker needs physical access. It is also meant to be destroyed in step 4.
For fleets, bake your own hash over `etc/shadow` via `mkosi.local.conf`
`ExtraTrees=`.

**One command.** The record is a plain file on the writable `/etc` subvolume,
so this needs no rebuild and no credentials:

```bash
# 1. Log in at the CONSOLE as root / changeme.

# 2. Create your user. Pick the real name now — a homed user cannot be
#    renamed later. Sysext groups (libvirt, incus-admin) are bound by the
#    user-groups.d drop-ins, baked profile or not.
myosi user-create <you> homed 1000 wheel,video,render,input,kvm

# 3. Rotate off the bootstrap password.
homectl passwd <you>          # classic users: passwd <you>

# 4. Verify you can log in as <you> on another TTY (Ctrl-Alt-F2) BEFORE
#    the next step — locking root with no working user leaves you with
#    only the USB installer as a way back in.
passwd -l root

# 5. Name the host.
hostnamectl hostname <hostname>

# 6. Finalize data-luks (step 3d) and verify the host. This must report
#    "bootstrap key no longer unlocks" before the disk counts as encrypted.
myosi security-check
```

##### `myosi user-create` parameters

Positional, in this order. Only `name` is required; everything after it has a
default. To set a later one and skip an earlier one, pass `""` for the gap —
`myosi user-create bob classic "" wheel` gives bob the `wheel` group and lets
the uid be chosen.

| # | param | required | default | notes |
|---|---|---|---|---|
| 1 | `name` | **yes** | — | lowercase letters, digits, `_`, `-`. Cannot be renamed later for a homed user |
| 2 | `storage` | no | `classic` | `classic` or `homed`. See the table above |
| 3 | `uid` | no | next free | also used as the gid. Pick `1000` for the primary user |
| 4 | `groups` | no | none | comma-separated, e.g. `wheel,video`. Becomes `memberOf` |
| 5 | `shell` | no | `/usr/bin/fish` if present, else `/bin/bash` | must exist on the host |
| 6 | `realname` | no | unset | the GECOS field |

Two environment variables affect creation:

| variable | default | effect |
|---|---|---|
| `MYOSI_BOOTSTRAP_PASSWORD` | `changeme` | initial password for the new account |
| `MYOSI_HOME_DISK_SIZE` | a third of free `/home`, capped at 50 GiB | homed LUKS image size, in bytes |

Sysext groups are **not** listed here — `libvirt`, `incus-admin` and friends
come from the `user-groups.d` drop-ins and are bound automatically, including
on a later `myosi extension-enable`.

##### What `myosi-users.service` will and will not change

It runs on every boot, so it is worth being precise about its reach. It only
looks at declared records — `/etc/myosi/users/*.user` and
`/usr/share/myosi/users/*.user`. A user you made by hand, with no record, is
never touched; with no records at all the sweep logs *"no identities declared,
nothing to do"* and exits.

For a user it does manage:

| | |
|---|---|
| password, shell, uid, gid, home | **never touched** |
| group membership | **re-applied every boot** |
| subuid/subgid range | added once; an existing entry is left alone whatever its size |
| linger | set at creation only |
| the account itself | created once; never removed or recreated |

Group membership is re-applied deliberately: that is how a group introduced by
a sysext reaches an existing user. The cost is that removing someone from a
group named in their record, or in a `user-groups.d` drop-in, does not stick —
edit the record instead. Linger is not re-applied for exactly the opposite
reason: nothing external ever turns it on, so re-asserting it could only
override a deliberate `loginctl disable-linger`.

One edge worth knowing: if a record declares a uid that some *other* account
already owns, the sweep binds groups to that other account rather than failing,
and skips creation. That keeps a host whose primary user predates the record
from being left without its sysext groups — but it does mean an undeclared user
can be modified by owning a declared uid.

##### What creation also does

`myosi-users.service` is enabled the first time you create a user, and from
then on re-applies group membership, subuid ranges and linger on every boot.
Creation itself is one-shot; that re-application is what makes a group
introduced by a sysext land on your user later without you doing anything.

It also allocates the `/etc/subuid` + `/etc/subgid` ranges rootless podman,
distrobox and incus need. Nothing else maintains those files — a homed record
has no field that feeds them, and `usermod --add-subuids` refuses homed users
because they are not in `/etc/passwd`; for classic users `useradd` would
allocate a narrower 65536-wide range from `login.defs`, which is suppressed so
both kinds match. The helper takes the first free `1000000`-wide gap at or
above `100000`, so it is safe on a pre-existing file with custom entries; an
existing entry for your name is left alone, and if nothing fits it says so
rather than writing a bad range.

```bash
myosi user-list      # who is declared, and what actually landed
myosi user-forget X  # stop re-applying X; the account itself is untouched
```

```bash
grep "^<you>:" /etc/subuid /etc/subgid
podman unshare cat /proc/self/uid_map     # as <you>, after logging in
```

**Alternative — create it by hand.** If you would rather not keep a record
file, `homectl create` does the same thing; these are the flags the helper
would have applied (`defcontext=` is REQUIRED, or SELinux denies
sudo/sshd/keyring — see 3a.1 for each one's rationale):

```bash
homectl create <you> \
    --uid=1000 --real-name="<Your Name>" --member-of=wheel \
    --shell=/usr/bin/fish --storage=luks --disk-size=50G --fs-type=btrfs \
    --luks-discard=yes --luks-offline-discard=no --auto-resize-mode=grow \
    --luks-extra-mount-options=defcontext=system_u:object_r:user_home_dir_t:s0
```

Enable the unit afterwards anyway — with no record file it skips creation
and does group binding only, which is exactly what you want at that point.

**Group memberships from sysexts** (`libvirt`, `incus-admin`, …) come from
`/usr/share/myosi/user-groups.d/*.conf`, which the same unit reads in its
second phase. That is why step 3 leaves the instance enabled rather than
just running it once.

Enabling works even though `/usr` is a read-only erofs image: `systemctl enable`
writes a symlink into `/etc/systemd/system/…​.wants/` pointing *at* the unit
in `/usr`. `/etc` is a writable btrfs subvolume on data-luks, so the
enablement also **survives A/B image updates** — the root slot rolls over,
`/etc` does not. (Enabling a **sysext-provided** unit this way is not safe:
the symlink dangles whenever that sysext is disabled. Those ship `Wants=`
drop-ins under `/usr/lib` instead — see
[Enabling units without presets](#enabling-units-without-presets-wants-not-upholds).)

**Creation is driven entirely by the record file.** The helper searches two
places, in order:

1. `/etc/myosi/users/<name>.user` — writable, operator-authorable
   post-install, survives A/B image updates. This is the one you use
2. `/usr/share/myosi/users/<name>.user` — baked, read-only erofs, so
   operators cannot add records here. Only `user.user` ships, as an example

With a record for `<name>`, enabling the instance creates the user and binds
groups. With no record it binds groups only — so sweeping a name you never
wrote a file for will not conjure a user. (Historically `user` was the one
exception: `user.user` used to be baked, so
enabling that instance does create the generic user.)

Editing the record later does **not** update an existing user — creation is
one-shot, gated on `homectl inspect`. Use `homectl update` for that.

To pre-bake a user on a rebuilt image instead, ship
`usr/share/myosi/users/<you>.user` through a private `mkosi.local.conf`
`ExtraTrees=` overlay — the boot sweep finds it. Do **not** additionally
enable `@user`: both instances claim UID 1000 and start in parallel, so
which one wins is a race. If UID 1000 is already taken by someone else the
helper never creates — it retargets group binding to the actual owner.

**What else is operator-enabled?** Almost nothing — the image is opinionated
and presets cover the rest:

| Unit | State | Enable when |
|---|---|---|
| `myosi-users.service` | enabled by `myosi user-create` | You want sysext group bindings kept in sync (above) |
| `systemd-homed-firstboot.service` | disabled | You want its interactive first-boot user wizard. It blocks an unattended install, and its `home.create.<name>` credential does not work on systemd 259 |
| `bootc-fetch-apply-updates.timer` | disabled **on purpose** | Never — it conflicts with sysupdate-driven UKI rollover |

Sysexts are **not** managed with `systemctl` — use `myosi extension-enable
<name>` (see 3e). Updates are deliberately manual (`myosi update`); there is
no auto-update timer. Only `fstrim.timer` and
`systemd-tmpfiles-clean.timer` run periodically.

#### 3a.1. User management with systemd-homed

Interactive users on myosi are owned by `systemd-homed`. The user
record ships as a declarative JSON file at
`/usr/share/myosi/users/<name>.user` (UID, shell, supplementary
groups, hashed password — NO secret/storage/diskSize, those are CLI
flags). `myosi-users.service` runs
`/usr/libexec/myosi/user-provision --storage=homed <name>` on first boot,
which calls `homectl create --identity=<file> --storage=luks
--disk-size=50G --luks-discard=yes --luks-offline-discard=no
--auto-resize-mode=grow --luks-extra-mount-options=defcontext=...` with the
bootstrap password fed via `PASSWORD` / `NEWPASSWORD` env vars.
After creation, homed registers the record in its private database
at `/var/lib/systemd/home/` and `homectl inspect` gates re-runs of
the script. `systemd-userdbd` resolves homed-managed users via NSS.

**Why env vars instead of `secret.password` in the JSON:** Fedora 44
ships systemd 259. systemd-homed 259 does NOT auto-process the
`secret` section of an identity passed via `--identity=` — that
landed in systemd 260+. On F44 the only path that actually seeds the
LUKS keyslot is `homectl`'s `PASSWORD`/`NEWPASSWORD` env vars. Once
F45 ships systemd 260+, `secret.password` in the identity file
becomes viable and the env-var path can retire.

**Adding a user:** drop `/usr/share/myosi/users/<name>.user` into
`mkosi.extra/` and add `enable myosi-users.service` to `50-myosi.preset`.
No script edits, no per-user unit.

**Storage backend:** `luks` (per-user LUKS2 image with btrfs inside,
50 GiB default). Defence in depth on top of data-luks: data-luks
protects the disk at rest; per-home LUKS protects one user's data
even against another user on the same booted system who gains root
and dumps `/var`. Trade-off accepted: first-boot `homectl create`
blocks 5-10 min on slow CPUs / emulated TPM during LUKS format.

```
/var/data-luks (LUKS + btrfs)
└── /home/
    └── user.home            ← LUKS image file (per-user encryption)
        └── (when activated → /home/user, inner btrfs)
```

**Sizing policy — `--luks-discard=yes --luks-offline-discard=no
--auto-resize-mode=grow`:** three mechanisms, easily confused. Two are
discard flags; the one that actually resizes the home is neither of them.
In `systemd-homework` they are three independent gates, all evaluated on
the same logout path (`src/home/homework.c:1014-1028`, systemd 259).

*Online* discard (`--luks-discard=yes`) is the `discard` mount option on
the inner btrfs. It reclaims space continuously while the user is logged
in, through the whole stack: inner btrfs → dm-crypt (`allow_discards`) →
loop device → `FALLOC_FL_PUNCH_HOLE` on the `.home` file → outer btrfs
frees the extents. A 50 GiB home holding 9 GiB really occupies ~9 GiB of
data-luks. This is what keeps the sparse image honest — keep it on.

*Offline* discard (`--luks-offline-discard=no`; systemd's default is
**on**) is a plain FITRIM at logout, in `home_trim_luks()`. We turn it
off because it reclaims almost nothing online discard has not already
reclaimed — it only truncates the tail of an already-hole-punched sparse
file. Turning it off also makes homed `fallocate()` the image instead, so
the file's *apparent* size stays at the full `--disk-size` (see the
sparse-copy warning in Troubleshooting). `fstrim.timer` (weekly, enabled
by default) remains the backstop.

*Auto-resize mode* (`--auto-resize-mode=grow`) is the one that resizes.
**It is not gated on either discard flag** — a common and expensive
misreading. `user_record_auto_resize_mode()` (`src/shared/user-record.c:2152`)
returns `shrink-and-grow` for **any** `--storage=luks` record that does
not set the field, and that mode makes `home_auto_shrink_luks()` minimize
the entire stack at logout — shrink btrfs to its floor, shrink LUKS,
truncate the image file, rewrite the partition table — then grow it all
back at the next login. Two problems:

1. **It stalls shutdown.** btrfs can only shrink online, via a slow
   relocate loop. A 50 G → 12 G minimize took 21 s of an otherwise 2 s
   shutdown on real hardware (NVMe, AES-NI).
2. **It corrupts the home's size when interrupted.** `systemd-homed`
   waits a hardcoded 30 s for the worker during shutdown, then `SIGKILL`s
   it — homed-internal, *not* tunable via `TimeoutStopSec=`. If the kill
   lands mid-relocate, btrfs ends up shrunk (~13 G) inside a still-50 G
   LUKS device. On the next boot homed's grow path compares the *image
   file* size against the record's `diskSize`, sees 50 G == 50 G, logs
   `Image size already matching, skipping operation`
   (`homework-luks.c:3245`), and never asks btrfs — so `df` reports a
   ~13 G home, permanently, until someone runs `btrfs filesystem resize
   max` by hand. Observed on 2 of 6 consecutive boots.

`grow` rather than `off`: it suppresses the logout shrink identically,
while keeping `home_auto_grow_luks()` on the activation path
(`homework-luks.c:1593`) as a repair route for an image that is already
too small — a restored backup, or a home shrunk before this setting was
applied. Once nothing shrinks the image, that path is a no-op that logs
`Image size already matching` and returns before touching the device.
Use `off` only if you want homed to never touch the geometry unasked.

Symptom to recognize: `btrfs filesystem usage $HOME` shows a large
`Device slack:` value. Repair is online and non-destructive:

```bash
sudo btrfs filesystem resize max /home/<user>
homectl update <user> --auto-resize-mode=grow    # stop it recurring
```

Note that `--luks-offline-discard=no` alone does **not** stop it: the
FITRIM disappears from the logout path, the minimize does not. The
giveaway in the journal is a `Ready to resize image size 50G → 11.9G`
line at deactivation on a record that already reports
`LUKS Discard: online=yes offline=no`.

**First-boot flow:**

1. Fedora's `sshd-keygen@.service` instances generate the host keys into
   `/etc/ssh/`. `myosi-sysext-relabel.service` orders itself
   `Before=sshd-keygen.target` so they land with the right SELinux labels.
2. `systemd-firstboot.service` and `systemd-sysusers.service` apply the
   identity credentials — hostname, locale, timezone, root password — taking
   the ESP's values if the installer staged any and the
   `/usr/lib/credstore/` defaults otherwise. `systemd-vconsole-setup.service`
   does the same for keymap and font, on this and every later boot.
3. `systemd-homed.service` starts, then `myosi-users.service` provisions
   every identity record under `/etc/myosi/users/` or
   `/usr/share/myosi/users/` — account, groups, subuid range, linger.
   **A stock image declares none**, so nothing is created: homed cannot
   rename a user later, so a generic image must not pick the name.
4. If nothing was staged, the operator logs in at the console as `root` /
   `changeme` and runs `myosi user-create <you> ...`, then `passwd -l root`.
   See [Post-installation](#post-installation).
5. (Optional) Operator runs `sudo loginctl enable-linger <you>`
   if they want rootless quadlets to keep running across reboots — or
   declares it up front with a `tmpfiles.extra` credential.
   Linger is NOT enabled by default, and on a LUKS-backed homed user it
   cannot give you an unlocked home at boot. **systemd-homed has no TPM2
   support** (no `--tpm2-device`; it offers password, PKCS#11, FIDO2 and
   recovery key), and there is no unattended activation path —
   `systemd-homed-activate.service` has no `ExecStart`, only
   `ExecStop=homectl deactivate-all`. A home is activated **by
   authentication** and locked otherwise; that is the point of homed. So a
   lingering `user@<uid>.service` starts with no accessible `$HOME`. Keep
   anything that must run before login out of the home — see `/srv/users`
   and `/var/lib/containers/users` in `tmpfiles.d/myosi.conf`.

**Post-install root access (fresh image state):**

| Path | State on fresh install | Notes |
|------|------------------------|-------|
| `/etc/shadow` `root` | locked in the image; `systemd-firstboot` sets the bootstrap password `changeme` from `/usr/lib/credstore/passwd.hashed-password.root`, or whatever the ESP staged instead | **Console only** — sshd offers no password method. Destroy it with `passwd -l root` once your user works |
| `/etc/ssh/sshd_config.d/50-myosi.conf` | `PermitRootLogin prohibit-password`, `PasswordAuthentication no`, `AuthenticationMethods publickey` | Root SSH via publickey only. The bootstrap password is **not** remotely usable |
| baked authorized_keys | none in the public image | Root SSH won't work until a key is shipped (overlay, `/etc` drop-in, or credential) |
| interactive user | **none** | You create it on first boot — see [Post-installation](#post-installation) |

So out of the box, only **root at the console** can log in. Everything else
starts from there. Override the bootstrap hash for real fleets by baking
your own over `etc/shadow` via `mkosi.local.conf` `ExtraTrees=`.

**Upgrading user's home to LUKS + TPM2 (single-host, console-driven):**

This is the in-place upgrade flow that works on a fresh install with
nothing but local console access. `homectl deactivate` refuses while
any user session is live, so we route the upgrade through a root
TTY session that owns no user state.

```bash
# Step 1 — from any user session (SSH or console), give root a
# password so we can switch to a root TTY shortly. sudo asks for
# user's password (changeme on first boot).
sudo passwd root

# Step 2 — log user out completely.
exit                                       # leave the SSH session, or
loginctl terminate-user user          # if you're at the console
# At the console: Ctrl-Alt-F2 → fresh login prompt.

# Step 3 — log in as root on a TTY console (tty1/ttyS0) with the
# password you just set. Root TTY login is allowed by default.
# Now run the upgrade from a root scope:
loginctl disable-linger user          # stop user@1000.service from auto-restart
systemctl stop user@1000.service           # ensure manager exits
homectl deactivate user               # unmount the subvol

homectl update user \
    --storage=luks \
    --disk-size=20G \
    --fs-type=btrfs                        # converts subvol → LUKS image, copies data in

# NOTE: there is no TPM2 auto-unlock for a homed home. homectl has no
# --tpm2-device/--tpm2-pcrs (they are rejected as unrecognized options);
# TPM2 enrolment applies to the DISK (data-luks, via systemd-cryptenroll),
# not to a homed user's home image. The home unlocks at authentication.
# The strongest unattended-adjacent option homed offers is --fido2-device
# (still requires the token to be present), or --recovery-key for break-glass.

loginctl enable-linger user   # only useful for user units that do NOT need $HOME
PASSWORD=changeme homectl activate user  # use the current user password

# Step 4 (optional, recommended) — re-lock root so password login goes
# back off. Root SSH-as-key still works if you've provisioned a root
# key via any of the sshd sources.
passwd -l root
```

Reversible — `homectl update user --storage=subvolume` shrinks back
out to a plain subvol (same deactivate-first requirement).

**Alternative: two-host upgrade (preferred if you have a second box):**

Faster, doesn't need a console. Requires root SSH access: ship a root
key at `/etc/ssh/authorized_keys.d/root`, via the
`ssh.authorized_keys.root` systemd credential, or in a private
`usr/share/myosi/ssh/authorized_keys.d/root` overlay.

```bash
# from a laptop with one of the root fleet keys:
ssh -i ~/.ssh/myfleetkey root@host

# on the host (root scope, no user session involved):
loginctl terminate-user user
loginctl disable-linger user
systemctl stop user@1000.service
homectl deactivate user
homectl update user --storage=luks --disk-size=20G --fs-type=btrfs
# No TPM2 step: homectl has no --tpm2-device (see the note above).
loginctl enable-linger user   # only useful for user units that do NOT need $HOME
PASSWORD=changeme homectl activate user
```

**Day-to-day operations:**

```bash
homectl list                              # all managed users + activation state
homectl inspect user                 # full record + disk usage
homectl passwd user                  # rotate password (re-keys LUKS slot)
homectl update user --disk-size=50G  # grow LUKS home (online)
homectl activate user                # manually mount home
homectl deactivate user              # unmount + lock (LUKS backend)
homectl lock user                    # lock without unmount (suspend)
homectl unlock user                  # unlock after suspend
```

**Recovery / drift / re-enrollment (LUKS backend only):**

```bash
# NOTE: a homed home is never TPM2-bound, so there is no PCR drift to
# recover from here. PCR drift affects the DISK keyslot (data-luks) — see
# "Re-enroll TPM2 after a firmware / SecureBoot / MOK change" below, which
# uses systemd-cryptenroll and is the real tool for that.

# Generate a one-time recovery key (print and store offline):
homectl update user --recovery-key
# Use it later to reset a forgotten passphrase.
```

**Snapshots and backups:**

```bash
# Operator-level whole-/home snapshot (captures all .home files atomically):
sudo btrfs subvolume snapshot /home /home/.snapshots/$(date -u +%Y-%m-%dT%H%M%S)

# Per-user snapshot inside LUKS home (user logged in):
btrfs subvolume snapshot ~ ~/.snapshots/before-experiment

# Backup a single user (LUKS backend, user logged out):
sudo cp --reflink=auto /home/user.home /backup/user-$(date +%F).home

# Restore on a new host:
sudo cp --reflink=auto /backup/user-2026-06-13.home /home/user.home
```

**Adding a new user (declarative):**

1. Generate a SHA-512 hash for the default password:
   ```bash
   openssl passwd -6 -salt $(openssl rand -hex 8) MyDefault123
   ```
2. Ship a new record at `mkosi.extra/usr/share/myosi/users/<name>.user`
   mirroring the user record's shape (`userName`, `uid`, `gid`,
   `realName`, `homeDirectory`, `shell`, `memberOf`,
   `privileged.hashedPassword`, `privileged.sshAuthorizedKeys`,
   `storage`). NOT `/usr/lib/userdb/` — homed refuses to create a user
   already visible to NSS as a static record.
3. If the user needs groups not yet in
   `mkosi.extra/usr/lib/sysusers.d/myosi-groups.conf`, add them there.
   Do NOT pre-declare the user's primary group — homed owns it.
4. Extend `firstboot-homed` to materialize the new user (currently
   hardcodes user; future iteration could loop over all
   `/usr/share/myosi/users/*.user`).
5. Rebuild + redeploy.

**Old hardware (pre-AES-NI):** the subvolume backend skips nested LUKS,
so there's no nested-crypto overhead. CPUs without AES-NI (Intel
pre-Westmere 2010, AMD pre-Bulldozer 2011) take a 50%+ throughput hit
with LUKS-backed homes — the auto-probe picks subvolume when no TPM2 is
present, which is the typical correlate.

#### 3a.2. Steam library and Flatpak conventions

Two paths kept out of /home so homed-managed homes stay lean:

- **Steam library** lives at `/var/games/steam`. Create it yourself —
  `sudo mkdir -p /var/games/steam && sudo chown $USER: /var/games/steam`.
  tmpfiles no longer pre-creates `/var/games`: it only made an empty
  root-owned parent, and the per-user subdirectory always had to be made
  and chowned by hand anyway. In Steam: Settings →
  Storage → Add Library Folder → `/var/games/steam`, mark as default
  for new installs. Game configs and save data stay in
  `~/.steam/steam/userdata/` (small).
- **Flatpak** installs go to `/var/lib/flatpak` system-wide by default
  (no `--user`). Shared across users. Per-app data lives in
  `~/.var/app/<app>/` (small).

Why outside /home: game binaries are public — no need for per-user
crypto on top of data-luks. Per-user LUKS homes default to 50 GiB which
Steam would blow past instantly; resize is easy (`homectl update
user --disk-size=200G`) but the out-of-home path is the cleaner
model.

#### 3b. Disk fills itself automatically on first boot

No manual resize step is needed. The initrd boot chain handles disk growth end-to-end:

1. `systemd-repart.service` runs after `sysroot.mount`, reads `/usr/lib/repart.d/*.conf` from the initrd, creates the `data-luks` partition (or grows it to fill the disk on subsequent boots), formats it as LUKS2 + btrfs, and creates `/var`, `/etc`, `/home`, and `/srv` subvolumes.
2. `myosi-data-attach.service` unlocks `/dev/mapper/data` and any present `data-N` pool members and runs `btrfs device scan`. `sysroot-.etc.mount` then mounts `subvol=/etc` at `/sysroot/.etc`, `myosi-etc-prepare.service` creates and labels the two layer directories inside it, and `sysroot-etc.mount` overlays them onto `/sysroot/etc`, before pivot (both mounts are inherited across `switch_root` — they are the data mounts with no unit in the main system); the explicit `var.mount` / `home.mount` / `srv.mount` units mount the siblings post-pivot. btrfs sees the full grown mapper size immediately.
3. Re-partition and growth on subsequent boots is automatic: repart grows the GPT partition before unlock, the mapper opens at the current partition size, and filesystem growth stays in the repart/grow path — not in `myosi-data-attach`.

Sanity-check after the first boot if you like:

```bash
df -h /var /home                                    # full disk capacity
sudo cryptsetup status var                          # LUKS device size = partition size
sudo gdisk -l /dev/disk/by-id/<your-nvme-id>        # no "Alt. header" warning
sudo btrfs filesystem show /var                     # btrfs span = LUKS payload
```

If you re-image the disk onto a larger drive, repart will grow the partition layout to fill the new free space on the next boot — no operator action needed.

#### 3c. Enroll signing certificates for Secure Boot, verity and sysexts

myosi uses two certificates:

| Cert | Purpose | Needed for |
|------|---------|------------|
| `boot.der` | boot chain trust | systemd-boot, UKI, signed kernel modules |
| `image.der` | image trust | dm-verity root hash, sysexts |

The files are available in two places:

```text
/efi/keys/boot.der       # vfat ESP copy, easiest for firmware setup UI
/efi/keys/image.der
/usr/share/myosi/keys/boot.der
/usr/share/myosi/keys/image.der
```

Preferred hardware path: enroll both certs into firmware **db**. Reboot into firmware setup, then use the Secure Boot key management UI:

```text
Secure Boot → Key Management → Authorized Signatures (db) → Append Key
```

Select the ESP volume and enroll:

1. `/keys/boot.der` as **Public Key Certificate**
2. `/keys/image.der` as **Public Key Certificate**

Do not replace `PK` or `KEK`; append to `db` only. Keep vendor/Microsoft keys unless you intentionally want a custom-only Secure Boot policy.

Alternative path: enroll through MOK when the machine boots through shim:

```bash
sudo mokutil --import /usr/share/myosi/keys/boot.der
sudo mokutil --import /usr/share/myosi/keys/image.der
sudo reboot
```

At MokManager, choose **Enroll MOK**, enter the temporary password, and reboot again. MOK is useful when firmware UI is painful. Firmware db enrollment is cleaner because the kernel loads db certificates into `.platform` directly. Either way, verify after boot:

```bash
sudo mokutil --sb-state
sudo keyctl list %:.platform
sudo keyctl list %:.machine
sudo dmesg | grep -iE 'verity|enokey' || true
```

Expected: `myosi DEV Boot` and `myosi DEV Image` appear in a trusted kernel keyring, and there are no `ENOKEY` verity errors when sysexts merge.

Secure Boot can be disabled and the base image will still boot, but signed verity/sysext validation still needs `image.der` available to the kernel. If sysext merge logs `key is not available`, enroll `image.der` through firmware db or MOK.

#### 3d. data-luks keyslot management

**On first boot, `systemd-repart` formats `data-luks` with a bootstrap key from the UKI (slot 0).** The key was generated at build time by `scripts/generate-bootstrap-key.sh` and embedded in the verity-baked root at `/usr/share/myosi/keys/data.key`. The initrd `myosi-data-attach` service probes this key first before falling through to TPM2/passphrase, so boot is non-interactive on systems with or without TPM2.

**THIS IS WHY THE FOLLOW-UP STEP IS MANDATORY.** The key is baked into the verity root and initrd inside every **public** release artifact, and CI deliberately reuses a stable `MYOSI_DATA_KEY` across releases. Anyone who obtains the disk can download the release, extract the key, and unlock the container; physical access to the ESP is not required. `/efi/keys/data.key` is not shipped, and is safe to delete on hosts built before this change. The build-time key is the active unlock token until you replace it.

Architecture chosen because:
- Universal: same image works on TPM2 hardware, no-TPM hardware (old machines, VMs without swtpm, servers with TPM disabled in BIOS).
- No boot hangs: first boot uses the key file, subsequent boots use the key file too (until wiped) so the host never gets stuck at an unlock prompt during install.
- Operator chooses when to finalise: enroll TPM2 (if available) and/or a passphrase, then wipe the bootstrap slot. After that, the embedded key matches no slot and is dead weight in the UKI.

To finalise the install you typically:
1. Enroll a real auth method (TPM2 if the host has one, passphrase otherwise).
2. Wipe the build-time bootstrap key slot.

Both must happen for the host to be considered installed. Until they do, treat the disk as if it weren't encrypted. `sudo myosi security-check` reports this explicitly and exits non-zero while the bootstrap key still opens the device.

On a host with no TPM (or a TPM you do not want to bind), kill slot 0 only after adding a passphrase; the initrd will then prompt on `console=tty0` at every boot. Use `systemd-cryptenroll --recovery-key` for an offline break-glass key. A headless host that cannot tolerate a prompt needs TPM2 or a FIDO2 token.

Reference for crypttab / luks tooling: `systemd-cryptenroll(1)`, `cryptsetup(8)`, `crypttab(5)`.

**Pick the device path once** (LUKS UUID is most stable):

```bash
DEV=/dev/disk/by-partlabel/data-luks
```

**List currently enrolled methods:**

```bash
sudo systemd-cryptenroll "$DEV"
# Fresh install: slot 0 is the bootstrap key-file slot created by repart.
sudo cryptsetup luksDump "$DEV" | grep -E 'Keyslots:|Tokens:|^  [0-9]+:'
```

**Add an operator passphrase** (authorize with the embedded bootstrap key file; this is the universal path on TPM and non-TPM hosts):

```bash
sudo cryptsetup luksAddKey --key-file /usr/share/myosi/keys/data.key "$DEV"
# Enter the new operator passphrase twice.
sudo systemd-cryptenroll "$DEV"
# Expect at least one operator-controlled password slot in addition to slot 0.
```

**Optional: add TPM2 auto-unlock** (authorize with the passphrase you just added, bind to PCR 7+14):

```bash
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 "$DEV"
sudo systemd-cryptenroll "$DEV"
# Expect both `password` and `tpm2` listed.
```

**Finalize: wipe the bootstrap key-file slot** (mandatory before treating the disk as encrypted):

```bash
# Repart creates the bootstrap key in slot 0. Do this only after adding
# a passphrase, TPM2 token, or recovery key you have verified.
sudo cryptsetup luksKillSlot "$DEV" 0

# Verify the embedded key is dead. This command should FAIL.
sudo cryptsetup luksOpen --test-passphrase \
    --key-file /usr/share/myosi/keys/data.key "$DEV" \
    && echo "ERROR: bootstrap key still unlocks" \
    || echo "ok: bootstrap key no longer unlocks"

sudo systemd-cryptenroll "$DEV"
sudo reboot
```

**Switch to passphrase-only boot** (wipe TPM2 keyslot, if you enrolled one):

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 "$DEV"
# Verify: only `password` remains.
sudo systemd-cryptenroll "$DEV"
sudo reboot
# Next boot prompts for the passphrase on the console.
```

**Re-enroll TPM2 after a firmware / SecureBoot / MOK change** (you must already have a passphrase keyslot or recovery key — cryptenroll requires an existing unlock method):

```bash
sudo systemd-cryptenroll --wipe-slot=tpm2 \
    --tpm2-device=auto --tpm2-pcrs=7+14 "$DEV"
# Prompts for the existing passphrase, then enrolls the new TPM2 slot.
sudo reboot
```

**Generate a one-time recovery key** (single-use printable, store offline; useful when both TPM2 and your passphrase have failed):

```bash
sudo systemd-cryptenroll --recovery-key "$DEV"
# Print the displayed key and store it in a safe. Won't be shown again.
```

**Remove a slot you no longer want** (passphrase or recovery):

```bash
sudo systemd-cryptenroll --wipe-slot=password "$DEV"
sudo systemd-cryptenroll --wipe-slot=recovery "$DEV"
```

**Safety**: NEVER wipe the last unlock method. cryptsetup does not prevent this — verify after every wipe with `systemd-cryptenroll "$DEV"` that at least one of `tpm2`, `password`, or `recovery` remains. Otherwise the disk is unrecoverable on next boot.

> The `tpm2-device=auto` fallback in `myosi-data-attach`'s `unlock_one` function is harmless when no TPM2 token is enrolled: `systemd-cryptsetup attach` tries TPM2, finds no token, and falls through to the passphrase prompt on the console. No config edit required after `--wipe-slot=tpm2`.

#### 3e. Enable sysext features

Sysexts are signed `.raw` images that merge into `/usr`. Optional sysexts are disabled until the host opts in; `containers` and `virt` are the exception today because their profiles are baked into the base. The helper writes the feature drop-in (`/etc/sysupdate.d/<name>.feature.d/enable.conf`), downloads the release asset for the BOOTED image's `IMAGE_VERSION` (public repo, plain HTTPS — no GitHub auth needed) into the versioned store at `/var/lib/myosi/extensions/`, and refreshes the sysext overlay (`sysext-select` links the matching version into `/var/lib/extensions/`). From then on `myosi update` moves the sysext forward in lockstep with the base image.

Enable the features this host needs:

```bash
# containers/virt are baked into the base today (mkosi.conf Profiles=...).
# Do NOT enable their sysexts yet: they duplicate the baked packages and
# are retained only for the future sysext-only transition.
# sudo myosi extension-enable containers
# sudo myosi extension-enable virt
sudo myosi extension-enable desktop        # niri, terminals, waybar, pipewire, mesa
sudo myosi extension-enable devel          # gcc, binutils, make, cmake, common -devel
```

With `desktop`, tty1 becomes the login screen: **greetd** runs the **tuigreet** text
greeter there and starts niri itself once you log in (F3 picks another session from
`/usr/share/wayland-sessions`). Every other VT keeps its kmscon console
(`Ctrl+Alt+F2`…) for console-only work. greetd's config lives in
`/usr/share/myosi/greetd/config.toml` because a sysext cannot ship `/etc`; a
`greetd.service` drop-in points greetd at it. `display-manager.service` is linked to
greetd too, but `graphical.target` wanting that alias is not enough: the boot
transaction is resolved before the sysext merges, so a `graphical.target.d` drop-in
lists `Wants=myosi-greetd-start.service` for `sysext-wants` to start, and a tmpfiles
line creates `/var/lib/greetd`, which the RPM ships under `/var`. That helper starts
greetd unless a console runs on tty1: greetd `Conflicts=` with the tty1 consoles, so
enabling `desktop` on a running host from the tty1 console would otherwise kill that
session. In that case greetd takes over tty1 at the next boot. kmscon is kept off tty1: from 10.1.2 it
switches VTs on Alt/Logo+Left/Right even while a GUI started with
`kmscon-launch-gui` runs on its VT, which turned niri's focus bindings into VT
switches. Fedora's SELinux policy already treats `/usr/bin/greetd` as a display
manager (`xdm_exec_t`), so no extra module is needed. The `greetd.service` drop-in
also keeps boot output off tuigreet: `Type=idle` plus a reset, hung-up and cleared
tty1 (`TTYVTDisallocate=`), as `getty@.service` prepares its console, because the
cmdline's `systemd.show_status=true` prints boot lines on the active VT. Unlike getty
and NixOS's greetd module it sets no `StandardInput=tty`: that makes tty1 greetd's own
controlling terminal, and greetd then fails with "unable to take controlling terminal:
EPERM" and never shows the greeter.

`zfs` is not in releases while OpenZFS lacks support for the image kernel; do not enable it.

NVIDIA hosts must pick exactly one branch:

```bash
sudo myosi extension-enable nvidia         # Turing+ / RTX generations, open kmod
sudo myosi extension-enable nvidia-580xx   # Maxwell/Pascal/Volta legacy branch
```

NVIDIA containers use **CDI**: the sysext ships `nvidia-cdi-refresh.{path,service}`,
which writes `/var/run/cdi/nvidia.yaml`, and `--device nvidia.com/gpu=all` hands a
container the GPU. The base image ships no legacy OCI hook. Clients that cannot
pass a CDI device (Wolf's per-session containers arrive through podman's
docker-compat API) need a host-local hook in that host's own `/etc`.
`myosi security-check` reports a missing CDI spec.

Disable a feature:

```bash
sudo myosi extension-disable <name>
sudo reboot
```

Inspect extension state:

```bash
sudo myosi extension-list
sudo systemd-sysext list
```

#### 3f. Update base system and sysexts

The repo is public: `systemd-sysupdate` fetches straight from the GitHub release (`url-file` sources — the release's `SHA256SUMS` manifest enumerates versions, payload hashes are verified unconditionally, GitHub's asset redirects are followed). No `gh` auth, no local staging step.

Recommended all-in-one update:

```bash
sudo myosi update
sudo reboot
```

`myosi update` prints a warning when the public bootstrap key still unlocks `data-luks`; finalize the host (step 3d) before treating the disk as encrypted.

One `systemd-sysupdate update` run covers the whole generation atomically: base root + verity + verity-sig + every feature-enabled sysext share one version identifier in `/usr/lib/sysupdate.d/`, and sysupdate never offers a version unless ALL of those transfers have assets for it. The UKI transfer is numbered last (`90-uki.transfer`) so the entry point is written only after everything else landed.

Updates stage only: the new root lands in the inactive A/B slot, the new UKI on the ESP with boot-counting armed (`+3` tries — sd-boot rolls back to the previous UKI/slot after repeated boot failures, `systemd-bless-boot` blesses a healthy boot), and new sysext versions land in the store at `/var/lib/myosi/extensions/` WITHOUT touching the running overlay — `sysext-select` keeps the booted image's versions merged until you reboot into the new slot. Rollback works the same way in reverse: booting the old slot re-selects the old sysexts. `systemd-bless-boot.service` is static and stays `inactive` until boot counting is active; `systemd-bless-boot-generator` pulls it into `boot-complete.target` when the booted UKI has a `+N` suffix, so check `/run/boot-counting` rather than `is-enabled`.

If you intentionally want live extension activation without rebooting:

```bash
sudo myosi update --refresh
```

That runs `systemd-sysext refresh` after staging. Note the refresh re-runs `sysext-select`, which keeps the BOOTED image's sysext versions active — a newer generation activates at reboot. Prefer reboot for root-coupled or kernel-module sysexts such as NVIDIA and ZFS.

Inspect or clean old generations:

```bash
sudo myosi status
sudo myosi vacuum
```

The transfer definitions live in:

```text
/usr/lib/sysupdate.d/            # host root, verity, verity-sig, UKI + sysext features (one @v generation)
```

Pinning: the `url-file` source sees only the LATEST release (`releases/latest/download/`), so `myosi update VERSION` works only when VERSION is the latest. To try a pre-release (never Latest, so no other host is offered it), run `sudo myosi update --tag 2026.11.15.01`: it points a temporary copy of the sysupdate definitions, feature drop-ins included, at that tag's `releases/download/<tag>/` and deletes it afterwards, so nothing on the host changes. Create the release with `gh release create <tag> --prerelease` before pushing the tag, so the build keeps it out of Latest. To roll back, boot the previous slot from the sd-boot menu; to install a specific sysext version, use `myosi extension-enable NAME VERSION` (direct per-tag download).

#### 3h. Manual sysext install without `extension-enable`

Use this only for debugging or one-off installs. The normal path is `extension-enable`.

```bash
# The version must match the booted image (kmod sysexts must match the
# running kernel; sysext-select prefers the booted IMAGE_VERSION).
VERSION="$(. /usr/lib/os-release && echo "$IMAGE_VERSION")"
ARCH=x86-64
EXT=containers

curl -fL -o "/tmp/${EXT}_${VERSION}_${ARCH}.raw" \
  "https://github.com/aboglioli/myosi/releases/download/${VERSION}/${EXT}_${VERSION}_${ARCH}.raw"

sudo install -D -m 0644 \
  "/tmp/${EXT}_${VERSION}_${ARCH}.raw" \
  "/var/lib/myosi/extensions/${EXT}_${VERSION}_${ARCH}.raw"

sudo systemctl restart systemd-sysext.service   # runs sysext-select, merges
systemd-sysext list
```

To make sysupdate keep that sysext updated in lockstep later, enable the feature gate too:

```bash
sudo mkdir -p "/etc/sysupdate.d/${EXT}.feature.d"
printf '[Feature]\nEnabled=true\n' | \
  sudo tee "/etc/sysupdate.d/${EXT}.feature.d/enable.conf"

sudo myosi update
```

#### 3i. Encrypted btrfs data pool — inspect and extend

**Every RPM-owned path under `/var` is discarded on a fresh install.** repart creates `/var` as an empty subvolume at first boot, so the 1826 `/var` paths the image's packages own never appear. Most are recreated on demand by their daemon or by a `StateDirectory=`, but not all: `/var/log/journal` is owned by the systemd RPM, and journald's default `Storage=auto` is persistent *only if that directory exists*. Without it a fresh install logs to `/run` and loses everything on reboot — precisely when the logs are worth having. `tmpfiles.d/myosi.conf` therefore creates it explicitly. If you hit a package that misbehaves only on a fresh install and works after you `mkdir` something under `/var`, this is the reason.


`/var` and `/home` are the two top-level subvolumes of the same encrypted btrfs filesystem on `data-luks`. Nested paths (`/var/tmp`, `/var/cache`, `/var/log`, `/var/lib/containers`, `/var/lib/libvirt`, `/var/lib/incus`) live as regular dirs inside the `/var` subvolume (no per-path subvol mount).

Reference: `btrfs(8)`, `cryptsetup(8)`, `crypttab(5)`.

**Inspect the current pool:**

```bash
sudo btrfs filesystem show /var
sudo btrfs filesystem usage /var
sudo btrfs subvolume list /var
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT,LABEL,UUID
```

**Secondary LUKS devices are discovered dynamically by the initrd helper.**

The primary `data-luks` partition is not selected globally by label. In the initrd, `myosi-data-attach.service` runs `/usr/libexec/myosi/data-attach`, which:

1. Finds `/sysroot`'s mount source, walks dm-verity slaves to the real root GPT partition, resolves the parent disk, and selects exactly one DPS `Type=var` partition on that same disk (**guard rail: primary `/var` must come from the boot disk**).
2. Unlocks it as `/dev/mapper/data` — tries the embedded key-file first (`/usr/share/myosi/keys/data.key`), falls through to `systemd-cryptsetup attach ... tpm2-device=auto,discard` for TPM2/passphrase.
3. Scans **every** disk for LUKS containers with `data-[0-9]+` labels and unlocks them as pool members (multi-disk hosts: secondary disks contribute their `data-N` containers regardless of which disk they sit on).
4. Runs `btrfs device scan` so the kernel knows about every multi-device pool member.
The helper stops there — it mounts nothing. Assembling `/etc` is three later units in the same pre-pivot chain: `sysroot-.etc.mount` mounts `subvol=/etc` at `/sysroot/.etc`, `myosi-etc-prepare.service` creates `/.etc/etc` and `/.etc/.work` and stamps `etc_t` on both, and `sysroot-etc.mount` mounts the overlay. All three carry `OnFailure=emergency.target`, so a broken assembly reaches the initrd emergency shell instead of freezing PID 1.

Both mounts it makes are inherited across `switch_root`, which is why there is no `etc.mount` unit in the main system (`systemctl status etc.mount` shows it `Loaded: loaded (/proc/self/mountinfo)`). Both mount units carry `IgnoreOnIsolate=yes`: `initrd-cleanup.service` isolates `initrd-switch-root.target` seconds before the pivot, and without it they are stopped and pid 1 switches root into an empty `/etc`. `/var` is NOT mounted in the initrd — the shipped `var.mount` unit mounts it post-pivot, same lifecycle as `home.mount` and `srv.mount`. These are explicit units, **not** gpt-auto output: `systemd-gpt-auto-generator` is unreliable on verity-protected installs (systemd 259), so myosi owns every post-pivot mount and pins `Options=` itself (a gpt-auto `var.mount` would use btrfs defaults and lose `compress=zstd:3` + `noatime`). On a running host `ls /run/systemd/generator/*.mount` is empty — confirmation that nothing is auto-generated.

There is no sealed-root `/etc/crypttab`, no pre-declared slot list, and no runtime udev/template service for `data-N`. Any `data-N` device that gates `/var` must be present during initrd boot so `myosi-data-attach` can unlock it before the btrfs mount. Post-switch hotplug of unrelated encrypted disks belongs in operator-managed `/etc/crypttab` (persistent on the `/etc` subvol) or explicit units, because those disks do not gate the `/var` or `/etc` subvolumes that the boot path requires.

**Critical systemd behaviour notes that drove this design:**
- `systemd-gpt-auto-generator` does not mount non-root DPS `Type=var` partitions in the initrd; it would only handle `/var` after `switch_root`. myosi relies on it only in the initrd, to find the verity root; after `switch_root` it is disabled (`systemd.gpt_auto=0`, it misbehaves on verity-protected installs) and every post-pivot mount is an explicit unit.
- myosi needs `/sysroot/var` AND `/sysroot/etc` before `switch_root` because both live as sibling subvolumes on the same `data-luks` btrfs volume.
- Global `PARTLABEL=data-luks` selection is unsafe when another myosi disk is attached. The initrd helper scopes primary `/var` selection to the same disk as the booted root.
- Pool members (`data-N`) are intentionally NOT scoped to the boot disk — multi-disk hosts keep their secondary LUKS containers on dedicated disks, and the scanner must find them across all available block devices.
- Pre-declared crypttab slots (`data-1..data-N nofail`) work but cap N and clutter the running system with pending jobs for unused slots.
- A runtime udev/template unlock path was tested and removed. It added a second automatic unlock path with ordering/escaping edge cases, while `myosi-data-attach` already must scan and unlock the complete btrfs pool before the `/sysroot/{var,etc}.mount` units fire.

**Label-namespace invariant:** `myosi-data-attach` scans LUKS container labels with `blkid -s LABEL` before unlocking. Reserve `data-[0-9]+` labels for LUKS containers that are actual members of the `/var` btrfs pool. Do not use that label pattern for unrelated encrypted disks, because present matching devices are treated as mandatory boot-time pool members.

**Add a second full-disk LUKS device to the `/var` btrfs pool:**

```bash
# Pick by-id for stability across reboots
DISK=/dev/disk/by-id/nvme-MODEL_SERIAL

# Wipe any existing FS signatures
sudo wipefs -a "$DISK"

# luksFormat. The --label MUST match the data-<digit>+ pattern that
# myosi-data-attach scans for in the initrd; data-1, data-2, etc. `--force-password`
# bypasses the libpwquality dictionary check (cracklib-dicts is not
# in the base image). Type the new passphrase twice when prompted.
sudo cryptsetup luksFormat --type luks2 --label data-1 --force-password "$DISK"

# Open and map (use the same name as the LUKS label so the mapper
# name matches the next boot's myosi-data-attach mapping).
sudo cryptsetup luksOpen "$DISK" data-1

# MANDATORY: enroll a TPM2 keyslot so the disk unlocks silently on
# every boot. Without this, cryptsetup at boot falls through to the
# console passphrase prompt; on an unattended boot or a headless
# server it just hangs (no operator at the console to type).
# Bind to PCR 7+14 — same policy as the primary, stable across UKI
# updates.
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 "$DISK"

# Add to the btrfs pool
sudo btrfs device add /dev/mapper/data-1 /var

# Convert to keep data single (full capacity, no redundancy)
# and mirror metadata + system across both disks
sudo btrfs balance start -dconvert=single -mconvert=raid1 -sconvert=raid1 /var
sudo btrfs balance status /var

# Verify
sudo btrfs filesystem show /var
sudo btrfs filesystem usage /var | head -25
df -h /var
sudo reboot     # confirm everything comes up cleanly
```

On reboot, both disks unlock silently via TPM2 (no passphrase prompt). btrfs assembles the multi-device pool, `/var` mounts.

**If you skipped the TPM2 enrollment**, every boot prompts for `data-1`'s passphrase on the console after primary's TPM unlock. Fine on a workstation; broken for headless / unattended setups. Always enroll.

**Need more secondary disks?** Use the next `data-N` LUKS label; there is no fixed slot cap. For LUKS volumes that don't gate `/var` itself — external archives mounted after multi-user.target, opt-in encrypted home subvols — operators can edit `/etc/crypttab` post-boot (persistent on the `/etc` btrfs subvol); those entries don't need to exist in the initrd because they aren't required during the boot path that builds `/var` and `/etc`.

**Create a separate encrypted btrfs pool** (e.g. for archive storage at `/mnt/data`):

```bash
# Encrypt each device
for D in /dev/disk/by-id/nvme-X /dev/disk/by-id/nvme-Y; do
    L=$(basename "$D")
    sudo wipefs -a "$D"
    sudo cryptsetup luksFormat --type luks2 --label "pool-$L" --force-password "$D"
    sudo cryptsetup luksOpen "$D" "pool-$L"
    echo "pool-$L  UUID=$(sudo cryptsetup luksUUID $D)  none  discard" | \
        sudo tee -a /etc/crypttab
done

# Format btrfs across the mapper devices with whatever profile you want
sudo mkfs.btrfs -L pool -d raid1 -m raid1 /dev/mapper/pool-*

# Mount
sudo mkdir -p /mnt/data
UUID=$(sudo blkid -s UUID -o value /dev/mapper/pool-* | head -1)
echo "UUID=$UUID  /mnt/data  btrfs  defaults,noatime,compress=zstd:3  0 0" | \
    sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount /mnt/data
```

**Btrfs profile cheat sheet:**

| Profile | Min devices | Redundancy | Use |
|---------|-------------|------------|-----|
| `single` | 1 | none | max capacity, backup required |
| `raid0` | 2 | none | striped, no redundancy |
| `raid1` | 2 | one mirror | default safe multi-disk |
| `raid10` | 4 | mirrored stripes | 4+ disk VM/storage host |
| `raid1c3` | 3 | three copies | high redundancy |
| `raid1c4` | 4 | four copies | high redundancy |

Convert profiles in-place with `btrfs balance start -dconvert=PROFILE -mconvert=PROFILE /var` (data + metadata) or use separate `-d` / `-m` / `-s` if you want different profiles for each chunk class.

**Operator rules:**

- Always keep backups. btrfs redundancy is availability, not backup.
- Do NOT add USB / removable disks to `/var` — boot depends on every crypttab device unlocking.
- Prefer `raid1` for persistent data on two or more disks.
- Periodic scrub on redundant pools:

```bash
sudo btrfs scrub start -Bd /var
sudo btrfs scrub status /var
```

#### 3j. Host LAN bridge (base image, any profile)

`br0` is what lets anything on this host be a peer on the physical LAN
instead of hiding behind the host's address. One bridge serves every
consumer, which is why it ships in the base image rather than in a
sysext: a containers-only host wants the same link, and reaching it
through the `virt` sysext meant installing qemu to get a bridge.

```bash
sudo myosi bridge-create

# If the auto-detected iface is wrong:
sudo myosi bridge-create --iface=enp3s0

# The bridge, its slaves, its address:
myosi bridge-status

# Undo — the physical iface gets a plain connection back:
sudo myosi bridge-delete
```

`bridge-create` enslaves the default-route iface and moves the host's
address onto the bridge, which takes the slave's MAC so the host keeps
its own DHCP reservation. Idempotent — every step checks first, so it is
safe to re-run after a partial failure. `--name=` builds a differently
named bridge when one is not enough.

What can attach to it:

| Consumer | How |
|---|---|
| libvirt | `<interface type='bridge'><source bridge='br0'/>` — no libvirt network needed, see step 3k |
| podman | a `.network` with `Driver=bridge`, `InterfaceName=br0`, `Options=mode=unmanaged`: podman adds a veth and manages nothing else — no NAT, no firewall rules, no port forwarding |
| Incus | `nictype=bridged, parent=br0` |

A bridge port and a macvlan child are not interchangeable here. macvlan
also gives a container its own LAN address, but the kernel isolates a
macvlan child from its parent, so **the host cannot talk to it**; a veth
on `br0` has no such limit. macvlan is also impossible once the NIC is
enslaved — `ip link add link enp3s0 ... type macvlan` fails with `Device
or resource busy` — so on a bridged host the unmanaged-bridge network is
how a container gets its own LAN IP.

**Over SSH.** `bridge-create` takes the physical iface down for 5-30 s
while `br0` inherits its address. If anything fails between those two
points the script restores the previous connection on the way out, but
on a headless host a dead-man's switch is still the cheap insurance:

```bash
sudo systemd-run --on-active=180 nmcli con up "$OLD_CONNECTION"
```

**Wireless hosts cannot do this.** A station-mode 802.11 link drops
frames whose source MAC is not the associated station's, so a bridged
guest's traffic disappears. The script refuses to enslave a wireless
iface rather than build a bridge that silently fails. On a laptop, pass
`--iface=<ethernet>` with a cable in.

**`br_netfilter`.** libvirt loads this module, and once loaded it can push
bridged frames through nftables — where firewalld's zone for `br0` starts
applying to traffic that is supposed to be plain L2. `myosi bridge-status`
warns when `bridge-nf-call-iptables` is on; set it to 0 if attached guests
lose LAN traffic for no visible reason.

#### 3k. Virtual machines, if the `virt` sysext is enabled

Skip if you did not enable `virt`. There is no setup step: guests attach
straight to the bridge from step 3j with `<interface type='bridge'>`, so
libvirt needs no network of its own for them. Create the bridge first
(`sudo myosi bridge-create`), then define domains as usual.

**What is deliberately not configured:**

- *No libvirt network for `br0`.* A `<forward mode='bridge'/>` network
  only gives the host bridge a name inside libvirt; `type='bridge'`
  reaches the same bridge without it.
- *No storage pools.* Domains reference disks by absolute path, and
  libvirt needs no pool for `<disk type='file'>`. Pools are a
  virt-manager convenience, not a requirement.
- *The `default` NAT network is left as libvirt ships it* (`virbr0`,
  autostarted), for guests that must not be on the LAN.
- *No directory creation by hand.* `/var/lib/libvirt/images` (2775
  qemu:qemu) and `/var/lib/libvirt/isos` come from the sysext's
  `tmpfiles.d` drop-in, which is the single source of truth for their
  modes.

VM disks live under `/var/lib/libvirt/images`; ISOs under
`/var/lib/libvirt/isos`. These upstream-canonical paths line up with
stock SELinux policy (`virt_image_t` / `virt_content_t`) — no aliases or
local rules needed.

The whole `/var` tree libvirt needs is pre-created by the virt
`tmpfiles.d` drop-in, because repart leaves `/var` empty on first boot and
the daemons cannot always recreate their own directories — virtlogd could
not make `/var/log/libvirt`, and every domain start failed with `Unable to
open .../<domain>.log: Permission denied`. tmpfiles also applies the
`file_contexts` label instead of whatever the parent carries, so a path
whose policy type differs from its parent's (`qemu/` is `qemu_var_run_t`
under a `virt_var_lib_t` parent) comes up right from the first boot.

**`images/` is the only path flagged NoCOW**, which is the same scope
libvirt uses when it builds a btrfs storage pool. A qcow2 is overwritten
randomly and the guest checksums its own filesystem, so trading btrfs
checksums away is fair — and it avoids the spurious checksum errors
Windows guests produce under `cache=none`, having no stable pages.
Everything else stays checksummed: `nvram/` and `swtpm/` are small, rarely
written and precious. The parent `/var/lib/libvirt` is deliberately not
flagged, because `+C` on a directory is inherited only by entries created
afterwards — flagging it just leaked NoCOW into whatever libvirt created
next, which is why `swtpm/` came out NoCOW on one host and CoW on another.

Check with `lsattr -d /var/lib/libvirt/images`. On a host built before this
was fixed, set it by hand **while the directory is still empty** — `+C`
does not convert files that already exist.

Attach a guest:

```xml
<interface type='bridge'>
  <source bridge='br0'/>
</interface>
```

With `virt-install`, `--network bridge=br0`.

Remote virt-manager (it is not in the sysext — Flathub, or another host):

```bash
virt-manager -c qemu+ssh://user@<host>/system
```

### Useful diagnostics on a deployed host

```bash
# Boot chain + bootloader state
sudo bootctl status
sudo efibootmgr -v
ls /efi/EFI/BOOT/ /efi/EFI/Linux/

# Kernel keyrings
sudo keyctl list %:.platform
sudo keyctl list %:.machine

# Verity + sysext state
sudo veritysetup status root
sudo systemd-sysext status
sudo systemd-dissect /var/lib/extensions/<name>_<VER>_<ARCH>.raw

# Disk + LUKS + btrfs
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT,LABEL
sudo cryptsetup status var
sudo btrfs filesystem usage /var
sudo btrfs subvolume list /var

# Update state
sudo myosi status

# Signature validation failures
sudo dmesg | grep -iE 'verity|enokey' || true
```

---

## Configuring a host before its first boot (ESP credentials)

One generic image installs on every host. Everything per-host — SSH keys,
hostname, root password, users — arrives as a **system credential** staged
on that host's ESP, before the machine has ever booted.

That is the only surface available at that point: `~/.ssh/authorized_keys`
and `/etc/ssh/authorized_keys.d/` both live on `data-luks`, which
`systemd-repart` does not create until the first boot is already underway.
The ESP is vfat, writable from any laptop, and readable by the boot loader.

Everything below was verified by booting the image in a VM. The upstream
documentation describes a **newer systemd** than the 259 this image ships,
and several credentials it lists do not exist here.

### Credentials on the ESP must be encrypted — and even then, not everywhere

A plaintext `.cred` in `loader/credentials/` does not merely fail to
apply — it **breaks the boot**. `systemd-tmpfiles-setup*` fails at step
`CREDENTIALS` with `Broken pipe`, and static device nodes,
`/var/log/journal`, dbus-broker, NetworkManager, logind, homed and sshd
fall over behind it. A/B tested on one image: with plaintext files, that
cascade; without them, a clean boot.

systemd routes `$ESP/loader/credentials/*.cred` into the **`@encrypted`**
bucket — an ESP can be edited offline by anyone holding the disk, so
consumers must authenticate what they find there, and a plaintext file
cannot.

Encrypting them needs a key that exists *before the host does*, which
rules out `tpm2` (seals to a TPM that isn't installed yet) and `host`
(needs `/var/lib/systemd/credential.secret`). That leaves `--with-key=null`,
and systemd deliberately restricts when it will accept one:

| Secure Boot | TPM2 | plaintext | `--with-key=null` |
|---|---|---|---|
| off | present | **breaks boot** | works |
| **on** | **present** | — | **silently rejected** |
| on | absent | — | works |

All measured on this image, not inferred. The rejection is graceful — the
host boots cleanly and simply ignores the credential:

```
Credential uses null key intended for use when TPM2 is absent, but TPM2 is
present! Accepting anyway, since SecureBoot is disabled.
```

**So ESP credentials do not work on a Secure Boot host that has a TPM**,
which is myosi's own target profile. They do work on a TPM-less host with
Secure Boot on, and on anything with Secure Boot off.

**For an SB+TPM host, bake the key into a private image instead.**
`mkosi.local.conf` with `ExtraTrees=` overlaying your public key onto
`/usr/share/myosi/ssh/authorized_keys.d/root` puts it in the
verity-protected, signature-covered `/usr`, which is strictly stronger than
anything the ESP can offer — no new trust path, and the boot signing key
never leaves the build host. The cost is that such an image is not the
public generic one, so it needs its own release channel for `sysupdate`.

Everything else on that host still comes from the ESP after its first boot,
through `/etc/credstore/`, which is on the writable `/etc` overlay and is a
trusted source.

```bash
sudo systemd-creds encrypt --with-key=null --name=ssh.authorized_keys.root \
    ~/.ssh/id_ed25519.pub ssh.authorized_keys.root.cred
```

`--name=` must match the filename minus `.cred`, or the credential is
imported under the wrong name and silently ignored.

Be clear-eyed about what that buys: the null key is a constant compiled
into systemd, so anyone can decrypt or forge one. It provides no
confidentiality and no authenticity — it satisfies the format requirement
and nothing else, which is exactly why systemd refuses it on a host with
Secure Boot and a TPM. Public keys and password hashes belong on an ESP;
real secrets never do. For those, use `/etc/credstore.encrypted/` with
`--with-key=tpm2` once the host exists.

### How the credential arrives

`systemd-stub`, the EFI entry point inside the UKI, scans the ESP it was
loaded from and packs what it finds into a cpio the kernel unpacks over the
initrd:

| ESP directory | unpacks to | scope |
|---|---|---|
| `loader/credentials/*.cred` | `/.extra/global_credentials/` | whole boot partition |
| `EFI/Linux/<uki>.efi.extra.d/*.cred` | `/.extra/credentials/` | that one UKI |

PID 1 imports both **in the initrd only**, before any unit runs, and `/run`
survives `switch_root` so the real system inherits them. Use the global
directory: `Output=%i_%v_%a` renames the UKI every release, so a per-UKI
directory is orphaned by the first `myosi update`.

Note this is a different search path from the one units use for
`ImportCredential=`, which also covers `/etc/credstore/` and
`/usr/lib/credstore/`. Only real system credentials land in
`/run/credentials/@system/`, which is what `sshd`'s `AuthorizedKeysFile`
reads.

### What systemd 259 supports

| credential | effect |
|---|---|
| `ssh.authorized_keys.root` | root's keys. `sshd` reads it directly, and `tmpfiles.d/myosi.conf` copies it to `/etc/ssh/authorized_keys.d/root`, so one delivery is permanent |
| `passwd.hashed-password.root`, `passwd.shell.root` | root password and shell, first boot only |
| `firstboot.timezone` | `/etc/localtime` |
| ~~`sysusers.extra`~~, ~~`home.create.<name>`~~ | **not used** — users come from `myosi user-create`, see below |
| `tmpfiles.extra` | arbitrary `tmpfiles.d` lines — the general-purpose lever |
| `network.dns`, `network.search_domains` | resolver, via `systemd-resolved` |
| **`firstboot.hostname`** | **does not exist in 259** |
| **`system.hostname`**, `system.machine_id` | **not in 259's PID 1** |
| `firstboot.locale`, `firstboot.keymap` | inert — `/etc/locale.conf` and `/etc/vconsole.conf` ship in RPMs, and firstboot only fills in values that are unset |
| `network.network.*`, `link.*`, `netdev.*` | inert — generates networkd config, and myosi is NetworkManager-only |

### Users are not provisioned by credentials

Create them with `myosi user-create` once the host is reachable — the SSH key
the credential set already delivers is what gets you there. That recipe owns
the storage flags a LUKS home needs (`luks-offline-discard=no`,
`auto-resize-mode=grow`, without which the home shrinks on every logout), the
SELinux `defcontext`, a disk size computed from free space, the subuid/subgid
range rootless podman needs, sysext group bindings and linger.

Two credential routes were tried and removed, both measured on this image:

- **`home.create.<name>`** cannot work on systemd 259. With a `secret` section
  homed rejects the whole record (`Failed to execute operation: Invalid
  argument`); without one, `homectl` blocks on an interactive password prompt
  a credential cannot answer. `systemd-homed-firstboot.service` is disabled in
  the preset for that reason.
- **`sysusers.extra`** creates an account that bypasses `user-provision`: no
  subuid range, no sysext groups, no linger. It is also create-only, so every
  later edit to the record is silently ignored.

`myosi-users.service` is enabled in the preset regardless. It is the upkeep
sweep — group memberships that only appear when a sysext is merged, subuid
ranges — and it is what makes a record baked into a private image at
`/usr/share/myosi/users/<name>.user` actually get provisioned. It self-gates,
logging *"no identities declared, nothing to do"* when there is nothing to do.

### Hostname, and anything else with no credential

`tmpfiles.extra` covers it. `f+` truncates and rewrites, so it overrides a
file the image bakes:

```
f+ /etc/hostname 0644 root root - nas-01
```

Verified: the guest came up as `nas-01`. The same works for
`/etc/locale.conf`, `/etc/vconsole.conf`, or a NetworkManager keyfile
(mode `0600`, or NM ignores it).

### Why `/etc/shadow` ships with no root line

`systemd-firstboot` only fills in values that are **unset**. Any root line
at all — even a locked `!*` — makes `passwd.hashed-password.root`
unreachable and pins every host to one baked password, which defeats a
generic image. So the factory `/etc/shadow` carries only comments, and the
password comes from the credential: `/usr/lib/credstore/` provides the
`changeme` default, the ESP overrides it per host.

The same rule explains the rest of the table above, and it has a corollary
worth remembering: **deleting a file from `mkosi.extra/etc/` does not remove
it from the image.** `mkosi.finalize` snapshots the build-settled `/etc`,
RPM-provided files included. `/etc/hostname` was the only one this trick
worked for, and that is the one with no credential to replace it.

### Staging them on a disk

```bash
sudo just install /dev/nvme0n1

sudo mkdir -p /mnt/esp
sudo mount /dev/nvme0n1p1 /mnt/esp        # ESP is partition 1, 2 GiB vfat
sudo mkdir -p /mnt/esp/loader/credentials
sudo cp *.cred /mnt/esp/loader/credentials/
sudo umount /mnt/esp
```

Ready-made examples, and the loop that encrypts them, are in
`credentials/` in this repo.

The same drop works on the **installer USB** — the USB is the image, so you
can SSH into the live installer and run `myosi install /dev/nvme0n1` from
your laptop, which removes the last reason to attach a console.

### A credstore default makes a name un-overridable

Measured: where a name exists in **both** `/usr/lib/credstore/` and the
ESP, the credstore value won. `ssh.authorized_keys.root` and
`tmpfiles.extra` took effect from the ESP precisely because the image
ships no default for them; `passwd.hashed-password.root` and
`firstboot.timezone` did not, because it does.

So shipping an image default and allowing a per-host override are
mutually exclusive for the same credential name. Pick per name:

- `passwd.hashed-password.root` (`changeme`) and `firstboot.timezone`
  (`America/Argentina/Mendoza`) keep their defaults, so an unstaged host
  still has a console login and the right clock. Both are changed for good
  after first boot with `passwd` / `timedatectl set-timezone` — those write
  the `/etc` overlay upper, and `ConditionFirstBoot=yes` means the default
  never comes back to clobber them.
- `ssh.authorized_keys.root`, `tmpfiles.extra` and `network.dns` ship **no**
  default, so the ESP owns them.

`tmpfiles.extra` cannot write `/etc/shadow` — SELinux denies it
(`Failed to open/create file /etc/shadow: Permission denied`), so it is
not a way around the above.

### Verifying

```bash
systemd-creds list
systemctl --failed
hostnamectl hostname
cat /etc/ssh/authorized_keys.d/root
```

`systemd-tpm2-setup.service` failing on first boot is expected and is
allowlisted in `scripts/vm-test-assertions.sh`. Anything else in
`systemctl --failed` means a credential did not authenticate — check that
every `.cred` was encrypted.

---

## Installing into a VM (qcow2, Secure Boot, our keys)

The release `.raw` is a whole disk image, so a VM install is the same
operation as the hardware install above with `qemu-img` standing in for
`dd`: convert, grow, hand the firmware our two certificates, boot.
First-boot `systemd-repart` does the rest — it creates the B slots and
grows `data-luks` into whatever disk it finds (step 3b,
*Disk fills itself automatically on first boot*).

`just vm` already boots the build tree under Secure Boot for a quick
look, and `scripts/vm-boot-test.sh` builds a throwaway VM to assert
first-boot behaviour. This section is the other case: a VM you keep,
snapshot, and update like a real host.

**The certificates must be the pair that signed the image you are
booting.** A freshly generated keypair will not validate a downloaded
release. On any running myosi host they are at
`/usr/share/myosi/keys/{boot,image}.crt`; on a build host they are
`keys/boot.crt` and `keys/image.crt`.

### What the host needs

`qemu-img`, `qemu-system-x86_64`, `swtpm`, `edk2-ovmf` and `podman` — all
present on a myosi host through the baked `virt` and `containers`
profiles. Plus the certificate pair named above.

### The disk

```bash
# From a release…
gh release download 2026.09.03.01 -R <owner>/myosi -p 'myosi_*_x86-64.raw.zst'
zstd -d myosi_2026.09.03.01_x86-64.raw.zst -o myosi.raw

# …or from a local build
zstd -d build/myosi_*_x86-64.raw.zst -o myosi.raw

qemu-img convert -f raw -O qcow2 myosi.raw myosi.qcow2
qemu-img resize myosi.qcow2 64G
rm myosi.raw
```

The shipped raw carries only ESP + root-A + verity-A + verity-sig-A. The
resize is what gives repart room for the B slots and `data-luks`; below
~12 GiB there is nowhere to put them.

### The firmware varstore, carrying both certificates

```bash
mkdir -p vm && cd vm
cp /usr/share/myosi/keys/boot.crt /usr/share/myosi/keys/image.crt .

qemu-img convert -O raw \
    /usr/share/edk2/ovmf/OVMF_VARS_4M.secboot.qcow2 vars-template.fd
```

Start from the `.secboot` template, not the blank `OVMF_VARS_4M.qcow2`:
it already holds the Microsoft KEK/db that Fedora's signed shim chains to
(`ShimBootloader=signed`), and enrolling into the blank store yields a db
OVMF ignores. Convert to raw because `virt-fw-vars` reads and writes raw
varstores while Fedora 44 ships the 4M firmware as qcow2.

```bash
podman run --rm -v "$PWD:/w:z" -w /w registry.fedoraproject.org/fedora:44 bash -c '
dnf install -y -q python3-virt-firmware
G=$(cat /proc/sys/kernel/random/uuid)
virt-fw-vars --input vars-template.fd --output myosi_VARS.fd \
    --set-pk  "$G" boot.crt \
    --add-kek "$G" boot.crt \
    --add-db  "$G" boot.crt \
    --add-db  "$G" image.crt \
    --secure-boot'
```

In a container because `python3-virt-firmware` is not in the myosi image
and the root is read-only; `pip install virt-firmware` fails against the
image's Python 3.14 (no `crypt_r` wheel). `--set-pk` replaces PK only —
`--add-kek` and `--add-db` append, so the vendor keys from the template
survive. On a build host that has run `scripts/generate-keys.sh`,
`keys/OVMF_VARS-enrolled.fd` is already exactly this file.

**Both certificates go into db**, for the two different checks described in
step 3c (*Enroll signing certificates for Secure Boot, verity and
sysexts*). `boot.crt` is what the firmware validates sd-boot and the UKI
against. `image.crt` is the one the kernel copies into `.platform`, which
is the keyring every sysext signature is checked against.

Enrolling `boot.crt` alone still boots the base image — that is exactly
what `scripts/vm-boot-test.sh` does, and the roothash travels inside the
UKI that `boot.crt` signs, so the verity root maps without consulting
`.platform`. The gap shows up the first time you enable a sysext: the
merge fails with `key is not available` and the feature simply is not
there. Enroll both now rather than debugging that later.

### Booting it with plain qemu

```bash
mkdir -p tpm
swtpm socket --tpmstate dir=tpm --ctrl type=unixio,path=tpm/sock --tpm2 -d

qemu-system-x86_64 \
  -machine q35,smm=on -accel kvm -cpu host -smp 4 -m 4G \
  -global driver=cfi.pflash01,property=secure,value=on \
  -global ICH9-LPC.disable_s3=1 \
  -drive if=pflash,unit=0,format=qcow2,readonly=on,file=/usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2 \
  -drive if=pflash,unit=1,format=raw,file=myosi_VARS.fd \
  -drive if=virtio,format=qcow2,file=../myosi.qcow2 \
  -chardev socket,id=chrtpm,path=tpm/sock \
  -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-crb,tpmdev=tpm0 \
  -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device virtio-net-pci,netdev=n0 \
  -display gtk
```

`smm=on` together with `driver=cfi.pflash01,property=secure,value=on` is
not optional: without SMM the varstore stays writable from the guest and
Secure Boot is advisory rather than enforced. `disable_s3=1` because S3
resume and a locked-down pflash do not mix. The 4M code file pairs only
with a 4M varstore — the 2M `OVMF_VARS.fd` is silently rejected and the
firmware falls through to "No bootable option".

The TPM is not needed to boot — `data-luks` unlocks from the baked
key-file first — but step 3d's `systemd-cryptenroll --tpm2-device` needs
one, so attach it now rather than redefining the VM later.

Swap `-display gtk` for `-display none -serial mon:stdio` to run it
headless on the terminal you launched it from.

### Or defining it in libvirt

```bash
# still in vm/ from the previous step
sudo cp ../myosi.qcow2 /var/lib/libvirt/images/myosi.qcow2
sudo cp myosi_VARS.fd  /var/lib/libvirt/qemu/nvram/myosi_VARS.fd
sudo restorecon -v /var/lib/libvirt/images/myosi.qcow2 \
                   /var/lib/libvirt/qemu/nvram/myosi_VARS.fd

sudo virt-install \
  --name myosi --memory 4096 --vcpus 4 --cpu host-passthrough \
  --machine q35 --features smm.state=on \
  --boot loader=/usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2,loader.type=pflash,loader.format=qcow2,loader.readonly=yes,loader.secure=yes,nvram=/var/lib/libvirt/qemu/nvram/myosi_VARS.fd,nvram.format=raw \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk path=/var/lib/libvirt/images/myosi.qcow2,format=qcow2,bus=virtio \
  --network network=default --graphics spice --video virtio \
  --osinfo fedora-unknown --import --noautoconsole
```

`nvram=` uses our enrolled store in place; `nvram.template=` instead makes
libvirt copy it per domain. `restorecon` matters — an nvram or disk file
carrying a scratch-directory label is denied by svirt with an error that
reads like a firmware problem. Needs `virtqemud.socket` (or `libvirtd`)
running and the `default` network active; both come with the `virt`
profile (step 3k).

### Getting in on the first boot

The image ships no authorized keys. Either use the console bootstrap
credential and follow step 3a to create your user and lock root, or hand the
VM a key at launch — `tmpfiles.d/myosi.conf` consumes the
`ssh.authorized_keys.root` system credential, so no image change is
needed:

```bash
# qemu: one more flag on the command line above
-smbios type=11,value=io.systemd.credential.binary:ssh.authorized_keys.root=$(base64 -w0 < ~/.ssh/id_ed25519.pub)
```

```bash
# virt-install: same credential as an SMBIOS OEM string
--sysinfo type=smbios,oemStrings.entry0="io.systemd.credential.binary:ssh.authorized_keys.root=$(base64 -w0 < ~/.ssh/id_ed25519.pub)"
```

The equivalent domain XML, if the `--sysinfo` shorthand fights you:

```xml
<sysinfo type='smbios'>
  <oemStrings>
    <entry>io.systemd.credential.binary:ssh.authorized_keys.root=BASE64</entry>
  </oemStrings>
</sysinfo>
```

Then `ssh -p 2222 root@127.0.0.1` for the qemu form, or the address
`virsh domifaddr myosi` reports for the libvirt form.

### What the first boot is doing

There is no `quiet` on the cmdline, so this is all visible. In order:
sd-boot validates the UKI against db → the initrd's `systemd-veritysetup`
maps the signed erofs root → `systemd-repart` creates root-B, verity-B and
verity-sig-B and grows `data-luks` to fill the disk → `myosi-data-attach`
unlocks it with the baked key-file → the three initrd units assemble the
`/etc` overlay → `switch_root` → `var.mount`, `home.mount`, `srv.mount`.

It is markedly slower than every later boot. `systemd-tpm2-setup.service`
failing here is expected — `scripts/vm-test-assertions.sh` allowlists it as
a known first-boot failure — and is not worth chasing.

### Turning it into a real host

Identical to hardware, and the reasoning behind each line is in step 3a.
At the console as `root` / `changeme`:

```bash
myosi user-create <you> homed 1000 wheel,video,render,input,kvm
homectl passwd <you>
# log in as <you> on Ctrl-Alt-F2 and confirm it works BEFORE the next line
passwd -l root
hostnamectl hostname myosi-vm
```

Verify that second login first. Locking root with no working user leaves a
VM in the same place it leaves a laptop: reinstall.

### Verifying the trust chain inside the guest

```bash
bootctl status | head -20
sudo mokutil --sb-state
sudo keyctl list %:.platform
findmnt -no SOURCE,FSTYPE /usr
sudo veritysetup status root
systemd-sysext status
sudo dmesg | grep -iE 'verity|enokey' || true
```

Expected: Secure Boot enabled, both `myosi … Boot` and `myosi … Image`
present in `.platform`, `/usr` on erofs over `/dev/mapper/root`, and no
`ENOKEY`. Check the keyring specifically rather than concluding from a
successful boot — a missing image cert costs you sysexts, not the boot.

Opt-in sysexts are not in the disk image; add them the same way a hardware
host does (step 3e), or drop the raws into `/var/lib/extensions/` over SSH.
(`containers`/`virt` are baked into the base today; do not enable their
sysexts.)

### Sysexts in a VM

The VM already has containers/virt from the base. With the guest on the
network, `extension-enable` pulls an opt-in sysext matching the booted
`IMAGE_VERSION` straight from the public release over HTTPS (step 3e):

```bash
sudo myosi extension-enable devel
# sudo myosi extension-enable desktop
sudo reboot
```

Two VM-specific judgements. **Skip `nvidia`** — there is no GPU to drive,
and it is the sysext whose ffmpeg libraries shadow `desktop`'s. **`desktop`
merges cleanly but wants working GL** for niri, so it needs
`-device virtio-vga-gl -display gtk,gl=on` and is better treated as its own
experiment than as part of getting the VM up.

### Updates and rollback

```bash
sudo myosi update && sudo reboot
```

The same A/B model as hardware (step 3f): the new root lands in the
inactive slot, the UKI is written last with boot-counting armed, and sysext
versions stage into the store without touching the running overlay.
Rollback is the sd-boot menu, and the old slot re-selects the old sysexts.

qcow2 snapshots sit **underneath** all of that. `qemu-img snapshot -c` or
`virsh snapshot-create-as` rolls back both slots, the ESP and `data-luks`
together, so it is a fine "back to before I broke it" button but is not the
A/B rollback and should not be reasoned about as one. Take them with the VM
powered off.

---

## Upgrading an existing host to the sysext store model (one-time)

Hosts deployed before the store + selector model have (a) sysext raws as
REGULAR FILES in `/var/lib/extensions/` — the new `sysext-select` treats
those as operator overrides and keeps them merged forever, pinning stale
versions; (b) feature drop-ins under `/etc/sysupdate.extensions.d/` —
the new transfers live in `sysupdate.d`, so those features silently stop
updating. After booting the first image that ships `sysext-select`, run
once:

```bash
# Move sysext raws into the versioned store (selector takes over):
sudo mkdir -p /var/lib/myosi/extensions
sudo mv /var/lib/extensions/*_*_*.raw /var/lib/myosi/extensions/ 2>/dev/null || true

# Move feature enablement to the merged sysupdate.d component:
for d in /etc/sysupdate.extensions.d/*.feature.d; do
    [ -d "$d" ] || continue
    sudo mv "$d" "/etc/sysupdate.d/$(basename "$d")"
done
sudo rmdir /etc/sysupdate.extensions.d 2>/dev/null || true

# Old gh-fetch cache is no longer used:
sudo rm -rf /var/lib/sysupdate/*

sudo systemctl restart systemd-sysext.service   # sysext-select runs
sudo myosi status                               # verify features + selection
```

Leave any raw you deliberately hand-manage in `/var/lib/extensions/` —
that is exactly the operator-override case the selector respects.

**SELinux policy refresh:** no longer a manual step. The loaded policy at
`/etc/selinux/targeted/policy/` comes from the factory tree through the
overlay, so image-baked policy changes (e.g. the `myosi.cil` module that
lets `systemd-bless-boot` rename UKIs on the ESP — without it every
sysupdate-installed UKI stays unblessed and sd-boot rolls back) and
Fedora `selinux-policy` updates arrive with the image. Confirm nothing
local is shadowing it with `myosi etc-list selinux`. Runtime `semodule`
operations remain unsupported on deployed hosts (the module store is not
shipped); policy changes ship as images.

---

## Migrating an existing host to the /etc overlay

The `/etc` subvolume keeps its name; only its *contents* change meaning. It
used to hold `/etc` directly, and now it holds `etc/` (the upper) and
`.work/`. The migration is **additive**: build those two directories while
the old flat tree is still in place, so the previous A/B slot keeps booting
until you choose to delete it.

Because a pre-overlay host has that subvolume mounted at `/etc`, creating
`/etc/etc` and `/etc/.work` there produces exactly what the new initrd
looks for at `/.etc/etc` and `/.etc/.work`. No rescue environment needed.

**Clear the authselect checksum first — this is the lockout trap.**

```bash
sudo rm -f /var/lib/authselect/checksum
```

`authselect-apply-changes.service` reconciles the PAM stack at boot, but it
compares the profile *source* against that checksum — never the generated
files against `authselect.conf`. A host that already has a checksum is told
"Installed profiles did not change" and keeps whatever `/etc/authselect` it
is handed. Under the overlay that is the factory copy, and if the factory
copy lacks `pam_systemd_home.so` then **no homed user can authenticate, on
tty or over ssh**. `/var` survives the migration, so its stale checksum
survives with it. Removing the checksum makes the service regenerate.

The same rule applies forever after: never `myosi etc-reset authselect`
without clearing the checksum in the same breath.

Then compute what genuinely differs from the image you are about to boot —
not the one you are running:

```bash
sudo myosi update                                    # stage, do not reboot
sudo mount -o ro /dev/disk/by-partlabel/root-<NEW> /mnt/newroot
NEW=/mnt/newroot/usr/share/factory/etc

cd /etc
find . -mindepth 1 \( -type f -o -type l \) -printf '%P\n' | sort | while read -r f; do
    if [ -e "$NEW/$f" ] || [ -L "$NEW/$f" ]; then
        if [ -L "$f" ] || [ -L "$NEW/$f" ]; then
            [ "$(readlink -- "$f")" = "$(readlink -- "$NEW/$f")" ] || echo "differs  $f"
        else
            cmp -s -- "$f" "$NEW/$f" || echo "differs  $f"
        fi
    else
        echo "hostonly $f"
    fi
done
```

Everything absent from that list is byte-identical to the image and must
NOT be copied — that is the whole point. Review what remains and copy only
host identity and real local config into the upper:

```bash
mkdir -p /etc/etc /etc/.work
cd /etc
while read -r f; do cp -a --parents "$f" /etc/etc/; done < /root/etc-keep.txt
chmod 0000 /etc/etc/shadow /etc/etc/shadow- /etc/etc/gshadow /etc/etc/gshadow-
setfattr -n security.selinux -v system_u:object_r:etc_t:s0 /etc/etc /etc/.work
```

Keep: `machine-id`, `hostname`, `hosts` if edited, `localtime`, the ssh host
keys, passwd/shadow/group/gshadow plus their `-` backups, `subuid`/`subgid`,
`ld.so.cache` (it carries sysext library paths and nothing regenerates it
early), every `sysupdate.d/*.feature.d/enable.conf` (lose these and your
sysexts silently disable), the `systemctl enable` symlinks under
`systemd/system/`, and your own drop-ins.

Drop: `selinux/targeted/**` (the frozen policy — dropping it is the fix),
`ld.so.cache`'s siblings under `pki/ca-trust/extracted/`, `dconf/db/`,
`authselect/`, `.pwd.lock`, `.updated`, and anything that differs only
because the image changed underneath a file you never edited.

**Do not run `restorecon` on `/etc` between building the upper and
rebooting.** It relabels by path, and `/etc/etc/shadow` matches no rule —
it would lose `shadow_t` and break PAM after the switch.

Verify before rebooting: the entry count matches your keep list, the ssh
host keys are present, both feature `enable.conf` files are there, and
`/etc/etc` plus `/etc/.work` are `etc_t`.

Afterwards, `/.etc` still holds the old flat tree. Booting the previous
slot works exactly as before while it is there. Deleting it is the point of
no return:

```bash
sudo find /.etc -mindepth 1 -maxdepth 1 ! -name etc ! -name .work -exec rm -rf {} +
```

---

## Operating the `/etc` overlay

`/etc` is the union of the image's defaults (`/usr/share/factory/etc`)
and this host's changes (`/.etc/etc`). The upper is the complete record
of local drift, so these commands read it directly:

```bash
myosi etc-list            # every path this host changed or deleted
myosi etc-diff            # which paths differ from the image's defaults
myosi etc-diff hostname   # content diff of one path
```

`etc-list` marks deletions separately — removing a factory file leaves an
overlayfs whiteout, and it keeps hiding that path even if a later image
reintroduces it.

`/.etc/etc` is a normal directory, so `find /.etc/etc -type f` answers
"what did I change here" without any tooling at all.

### Giving a path back to the image

```bash
myosi etc-reset ssh/sshd_config.d/50-myosi.conf   # stop overriding it
myosi etc-prune                                   # what overrides nothing? (dry run)
myosi etc-prune apply                             # drop all of those
```

`etc-prune` finds two kinds of dead weight: upper files that are now
byte-identical to the image's version (something rewrote the file without
changing it, and it silently stopped tracking the image), and whiteouts
for files the image no longer ships.

Both commands end with **reboot to apply**. The kernel makes no promise
about the view of an overlay whose upper was edited underneath it, and
only the initrd can remount `/etc`, so the change is real on disk
immediately but `/etc` may keep showing the old content until the reboot.

### Recovery

| Situation | Move |
|---|---|
| One file broken | `myosi etc-reset <path>`, reboot |
| `/etc` broken enough that the host won't boot | boot the previous slot from the sd-boot menu; or from the USB installer, `mount /dev/mapper/data -o subvol=/etc /mnt` and fix `/mnt/etc` directly — it is a plain directory |
| Want the image's `/etc` wholesale | from rescue: `mount /dev/mapper/data -o subvol=/etc /mnt && mv /mnt/etc /mnt/etc.broken && mkdir /mnt/etc`, reboot |

Note that `restorecon -RF /etc` is safe but does nothing on a fresh
overlay: the factory tree is already labelled as `/etc` at build time via
the `file_contexts.subs` alias, so a forced relabel rewrites nothing and
copies nothing up. `myosi-sysext-relabel.service` still runs it because
files *created* at runtime do need it — ssh host keys land `etc_t` rather
than `sshd_key_t` — and since those files are already in the upper,
relabelling them causes no copy-up either.

---

## Updates (native sysupdate over GitHub Releases)

The deployed update interface is:

```bash
sudo myosi update
sudo myosi update --refresh
```

By default, updates are staged only. Reboot activates the new root, UKI, and sysexts together. `--refresh` is an explicit live-extension mode: it refreshes the active sysext overlays after staging, but `sysext-select` keeps the booted generation's versions merged, and it does not change the running root or restart affected services.

Under the hood, `myosi update` is a thin wrapper over the native mechanism:

1. `systemd-sysupdate update` reads `/usr/lib/sysupdate.d/` — `url-file` sources pointing at `https://github.com/aboglioli/myosi/releases/latest/download/`.
2. sysupdate downloads the release's `SHA256SUMS` manifest, enumerates versions from the asset filenames (`@v`), and only offers a version complete across the base transfers AND every enabled sysext feature — one atomic generation.
3. Payloads are downloaded (GitHub's redirects followed) and verified against the manifest hashes unconditionally; the artifacts additionally self-authenticate at boot (dm-verity signatures against the kernel `.platform` keyring, SecureBoot-signed UKI). `Verify=false` skips only the optional GPG signature on the manifest itself — flip it on later by shipping `SHA256SUMS.gpg` + `/etc/systemd/import-pubring.pgp`.
4. Root/verity/verity-sig land in the inactive A/B slot, sysext raws in the versioned store, and the UKI last (`90-uki.transfer`) with boot-counting armed (`+3` tries; `systemd-bless-boot` blesses a good boot, sd-boot falls back to the previous entry otherwise).

The boot loader follows the image one boot later. sysupdate never touches sd-boot, so `systemd-boot-update.service` (preset-enabled) runs `bootctl --graceful update` early on every boot: when the booted image's signed `/usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed` is newer than what the ESP holds, it replaces `EFI/systemd/systemd-bootx64.efi` and shim's second stage `EFI/BOOT/grubx64.EFI`, and leaves shim (`BOOTX64.EFI`) and MokManager alone. It never downgrades, so booting the previous slot keeps the newer loader. The loader has no A/B copy: a broken sd-boot needs the USB installer. To update without waiting for a reboot, run `sudo bootctl update`. To check, compare `bootctl status`'s "Current Boot Loader" with the image's `systemd-boot` package version.

Automatic updates: the stock `systemd-sysupdate.timer` can drive the same definitions unattended — enable it per host with `systemctl enable --now systemd-sysupdate.timer` (reboot remains manual).

## Filesystem maintenance (LUKS + btrfs, two nesting levels)

myosi has **two layered LUKS+btrfs stacks**:

1. **Outer pool — `data-luks`.** One LUKS container per disk (`/dev/mapper/data` + optional `data-N`). Inside: a single multi-device btrfs holding `/var`, `/etc`, `/home`, `/srv` as top-level subvolumes.
2. **Inner pool — per-user homed home.** systemd-homed creates `/home/<user>.home`, a sparse file on the `/home` subvol. Inside that file: another LUKS2 container wrapping another btrfs (mounted at `/home/<user>` on session activation).

Maintenance touches both. **Order matters: inner first, then outer.** Defragmenting the inner btrfs first coalesces extents inside the LUKS image; the image's storage backing on the outer btrfs then gets a chance to be defragmented as one contiguous-ish file. Doing outer first reorders blocks that the inner layer will immediately re-fragment with its own writes.

### Operations

| Operation | What it does | Cost |
|---|---|---|
| `btrfs scrub` | Reads every block, verifies checksums, repairs from redundant copy if profile allows (`dup`, `raid1`, ...). Detects bitrot. | I/O-heavy. Throttle for online operation. |
| `btrfs balance` | Re-spreads data across devices / chunk profiles. Useful after adding/removing a device, or when many small chunks accumulate. | Heavy. Don't run unless symptomatic. |
| `btrfs filesystem defragment` | Coalesces extents on specific files/dirs. Helps random-write workloads (qcow2 images, sqlite, journal). `-r` recursive. `-c<algo>` re-compress. | Moderate. CoW gets undone on touched files — snapshots of the same content get diverged. |
| `fstrim` | TELL underlying storage which blocks are free (`discard` ioctl). Improves SSD wear + LUKS allocation efficiency. | Cheap. Safe to run weekly. |

### Filesystem maintenance timers

```bash
systemctl list-timers --all
```

Shipped enabled: `fstrim.timer` (Fedora's weekly default; discards on every mounted FS that supports it) and `btrfs-scrub.timer` (monthly scrub of the pool).

**Scrub runs monthly by default.** The `btrfsmaintenance` package is installed, so the native units exist — `btrfs-scrub`, `btrfs-balance`, `btrfs-trim`, `btrfs-defrag`, each with a `.service` and `.timer`, plus `btrfsmaintenance-refresh.path` — and `/etc/sysconfig/btrfsmaintenance` already points them at this layout. Only the scrub timer is preset-enabled: data is single-copy, so nothing else would ever find silent corruption in data you have not read lately. Balance, trim and defrag stay off.

(`btrfs-progs` ships no systemd units of its own on Fedora. Earlier revisions of this document told you to enable a `btrfs-scrub@<mountpoint>.timer`; that template does not exist, and the command silently did nothing.)

#### What scrub actually does

It reads every allocated block, verifies it against its stored checksum, and where a second copy exists, rewrites the bad copy from the good one. It is not defragmentation, not balance, and it frees nothing.

Note what btrfs already does without it: **checksums are verified on every read**, so corruption in a file you actually use surfaces as an EIO the moment you touch it. Scrub's added value is finding rot in data you have *not* read lately, and exercising the disks so a failing device shows up in `btrfs device stats` before it takes something with it.

What it can repair depends on the profile, and on this layout the two halves differ:

| | profile | scrub can |
|---|---|---|
| metadata | `RAID1` | detect **and repair** from the mirror |
| data | `single` | detect only — there is no second copy |

So a reported data checksum error is a restore-from-backup signal, not something scrub fixes.

#### Running one by hand

Scrub is per **filesystem**, not per subvolume: `/var`, `/etc`, `/home` and `/srv` are all subvolumes of the same `data-luks` btrfs, so one pass over `/var` covers all of them and every `data-N` pool member. The verity-erofs root needs nothing — dm-verity hashes every block it reads.

```bash
sudo btrfs scrub start -B -c 3 -n 4 /var   # -B foreground, idle I/O class
sudo btrfs scrub status /var
sudo btrfs device stats /var               # non-zero counters = a disk going bad
```

`-B` keeps it in the foreground so you see the result; drop it to run detached and poll with `status`.

#### The schedule

`btrfs-scrub.timer` is enabled by `40-myosi-fedora.preset`: monthly (the 1st, 00:00), `Persistent=true` (a missed run fires at the next boot), idle I/O and CPU priority. The first run is the next 1st of the month, not the boot that enables it. To opt a host out:

```bash
systemctl list-timers btrfs-scrub.timer
sudo systemctl disable --now btrfs-scrub.timer
```

`mkosi.extra/etc/sysconfig/btrfsmaintenance` is the Fedora file with four values changed — `BTRFS_{SCRUB,BALANCE,TRIM}_MOUNTPOINTS` from `/` to `/var`, and `BTRFS_BALANCE_PERIOD` from `weekly` to `none`. Upstream aims at `/`, which here is read-only verity-erofs: `btrfs-scrub.sh` skips any non-btrfs path and exits 0, so the packaged default would have given you a green timer that scrubs nothing. `/var` alone suffices — one filesystem, four subvolumes. Balance is `none` because unattended balance on `Data,single` is operator judgment; trim is `none` so it does not collide with `fstrim.timer`.

The period keys are inert on their own. `btrfsmaintenance-refresh.service` reads them and writes `OnCalendar=` into `/etc/systemd/system/<unit>.timer.d/schedule.conf`, enabling or disabling each timer to match; `btrfsmaintenance-refresh.path` triggers it on config changes. Both are disabled by the base preset, so nothing reconciles behind your back — enable the path unit only if you want config edits to re-drive the timers:

```bash
sudo systemctl enable --now btrfsmaintenance-refresh.path
```

To change the cadence, set `BTRFS_SCRUB_PERIOD` to any `systemd.time(7)` calendar expression and run `sudo systemctl start btrfsmaintenance-refresh.service`. The drop-in lands in the `/etc` overlay upper, which is correct — it is a per-host decision.

Fedora ships no `btrfs-scrub@.timer` template; the units are plain, one per task, driven by this config file.

### Disk health and device firmware

Base ships `smartmontools`, `nvme-cli` and `fwupd`.

`smartd.service` is preset-enabled and skips itself in VMs. It polls every disk every 30 minutes and logs SMART health failures and attribute changes to the journal. On a warning, Fedora's `smartdnotify` also sends a critical desktop notification to graphical sessions (via `notify-send`, from the desktop sysext) and a `wall` message. There is no mail transport, so headless hosts only have the journal:

```bash
sudo smartctl -H -A /dev/nvme0     # overall health + attributes
sudo nvme smart-log /dev/nvme0     # NVMe wear (percentage_used), media errors, temperature
journalctl -u smartd --since "1 month ago"
```

`fwupd` updates device firmware from LVFS: NVMe/SATA SSDs, Thunderbolt and USB docks, Logitech receivers, and other peripherals whose vendors publish there. It is D-Bus activated, so no unit is enabled and nothing is checked or installed on a schedule:

```bash
fwupdmgr refresh           # fetch LVFS metadata
fwupdmgr get-updates
fwupdmgr update
```

**BIOS/UEFI capsule updates are not supported.** fwupd finds the ESP only through udisks2, and a capsule update needs `fwupd-efi` and a shim beside it on the ESP. None of these are in the image, so `/etc/fwupd/fwupd.conf` disables the `uefi_capsule` plugin rather than have it warn on every call. Update the BIOS from the vendor's own tool or firmware setup. The Secure Boot database plugins (`uefi_dbx`, `uefi_kek`, …) stay enabled.

### Manual maintenance — recommended cadence

**Weekly (timer):** `fstrim -av`. Already automated by `fstrim.timer`. Verify:

```bash
sudo journalctl -u fstrim.service --since "1 month ago"
```

**Monthly (timer):** `btrfs scrub`. One pass over `/var` scrubs the whole data-luks pool. Verify:

```bash
sudo btrfs scrub status /var           # the pool: /var /etc /home /srv
sudo btrfs scrub status /home/user     # a separate filesystem — see below
sudo journalctl -u btrfs-scrub.service --since "2 months ago"
```

An activated homed home is its own LUKS volume with its own btrfs inside it, so it is **not** covered by the pool scrub and no timer can reach it — it only exists while that user is logged in. Scrub it by hand from a session:

```bash
sudo btrfs scrub start -B -c 3 -n 4 /home/user
```

If scrub reports any uncorrectable errors, restore the affected files from backup and consider replacing the disk.

**Quarterly or on-demand:** defragment write-heavy paths. **Inner first, then outer.**

```bash
# 1) INNER: while the home is activated (user logged in OR `homectl activate`),
#    defrag the per-user btrfs. This coalesces extents inside the .home LUKS image.
sudo systemd-run --on-active=now --pipe \
    btrfs filesystem defragment -r -czstd /home/user

# 2) Cleanly close the homed home so the .home LUKS image is flushed.
homectl deactivate user

# 3) OUTER: defrag the host btrfs paths that are write-heavy AND
#    the now-flushed .home files. compress=zstd on outer collapses
#    the encrypted blob's storage (LUKS payload is random-looking so
#    zstd won't shrink the inner content, but the outer extent layout
#    benefits from defrag's coalescing).
sudo btrfs filesystem defragment -r -czstd /var/lib/containers
sudo btrfs filesystem defragment -r -czstd /var/lib/libvirt
sudo btrfs filesystem defragment -r -czstd /var/lib/incus
sudo btrfs filesystem defragment -r -czstd /var/log
sudo btrfs filesystem defragment -r /home/*.home   # the LUKS image files
```

**As-needed (rare):** balance. Symptoms = many partially-empty data/metadata chunks visible in `btrfs filesystem usage`:

```bash
sudo btrfs filesystem usage /var      # look at Data/Metadata allocation vs. used
sudo btrfs balance start -dusage=50 -musage=50 /var
sudo btrfs balance status /var
```

`-dusage=50` rebalances data chunks below 50 % usage. Conservative threshold. Don't run a full `btrfs balance start /var` unless you really need it — it rewrites every chunk.

### Caveats specific to this stack

- **Defrag breaks CoW shares.** If you defrag a file that has snapshots or reflink copies, the defragged copy diverges from the snapshot — disk usage can grow. Run defrag BEFORE creating long-lived snapshots, or skip defragmenting files with active snapshot trees.
- **Inner LUKS image is sparse.** Don't `cp` the `/home/*.home` file with a tool that doesn't preserve holes — it'll inflate to the full 50 GiB. Use `cp --sparse=always`, `rsync --sparse`, or `dd conv=sparse`.
- **fstrim depth.** `fstrim /home` discards free blocks on the OUTER btrfs only. Inside an activated home, run `fstrim /home/<user>` to discard at the inner-btrfs level — that releases blocks back to the LUKS image, which is then visible to the outer btrfs on next outer-level trim. Both layers benefit.

```bash
# Both-layer trim sequence:
sudo fstrim /home/user      # inner btrfs (homed home must be activated)
homectl deactivate user      # flush + close the LUKS image
sudo fstrim /var /etc /home /srv  # outer btrfs (covers everything on data-luks)
```

- **scrub vs. memory-mapped reads.** During an online scrub, processes can keep reading; throughput drops moderately. Avoid running scrub during latency-sensitive workloads (gaming, recording).
- **TPM2 auto-unlock + scrub.** Scrub touches the same disk that holds the auto-unlock LUKS keyslot. No conflict — scrub reads encrypted blocks, LUKS/dm-crypt handles decryption transparently. No re-enroll needed.

### Diagnostic one-liners

```bash
# Quick filesystem health overview
sudo btrfs filesystem show
sudo btrfs filesystem df /var
sudo btrfs filesystem usage /var | head -25
sudo btrfs device stats /var

# Scrub state. /var /etc /home /srv share one filesystem and report the
# same run; an activated /home/<user> is a separate one.
for m in /var /home/user; do
    echo "=== $m ==="
    sudo btrfs scrub status "$m" 2>/dev/null || echo "(not a btrfs mountpoint)"
done

# Most fragmented files (top N) — helps decide what to defragment
sudo find /var/lib/containers -xdev -type f -print0 |
    xargs -0 -I{} filefrag {} 2>/dev/null |
    sort -t: -k2 -nr | head -20
```

---

## Snapshots + rollback (manual)

`/var` and `/home` are btrfs. Snapshots are operator-driven via the raw `btrfs subvolume` CLI — no snapper, no auto-snapshot timer:

```bash
sudo btrfs subvolume snapshot -r /var  /var/.snap/before-rebuild
sudo btrfs subvolume snapshot -r /home /home/.snap/pre-backup

# List
sudo btrfs subvolume list /var | grep .snap/

# Rollback: snapshot the live subvol aside, then swap. Or
# inspect the read-only snapshot and copy back selectively.
sudo btrfs subvolume delete /var/.snap/before-rebuild   # when done
```

---

## Backup + recovery

Only `/var`, `/home`, and persistent `/etc` are unique host state. The signed root and sysexts are reproducible from this repository plus release artifacts.

**Back up regularly:**
- `/home/user` — user data, dotfiles, project checkouts not already pushed elsewhere
- `/var/lib/containers` — rootless/system container state if it is not disposable
- `/var/lib/libvirt/images` — VM disks
- `/var/lib/incus` — Incus instances and images
- `/etc` — local config (hostname, NetworkManager state, sshd keys, crypttab additions, etc.); now a first-class persistent btrfs subvol on `data-luks`
- `/var/lib/extensions` — installed sysext images
- `/var/lib/myosi/extensions/` — versioned sysext store (re-downloadable, but saves a fetch on restore)
- LUKS recovery passphrase — store outside the machine; TPM2 is convenience, not backup

**Recovery paths:**

| Failure | Recovery |
|---------|----------|
| Bad base update | sd-boot boot counting should roll back after failed boots. Manual path: press Space at sd-boot menu and select the previous UKI/root slot. |
| Bad sysext | Run `sudo myosi extension-disable NAME`, or boot previous base / emergency shell and remove the bad image from `/var/lib/extensions/`, then reboot. |
| Broken local `/etc` file | `myosi etc-reset <path>` then reboot — the overlay drops this host's copy and the image's version shows through again. A whole subtree works the same way. |
| Reset entire `/etc` to verity baseline | `mount /dev/mapper/data -o subvol=/etc,noatime /mnt && mv /mnt/etc /mnt/etc.broken && mkdir /mnt/etc && umount /mnt && reboot`. The old upper is kept next to the new one until you delete it. |
| Root corruption | dm-verity detects it. Boot the other slot or reinstall from the latest signed `myosi_*.raw.zst`; restore `/var` and `/home` from backup. |
| Lost LUKS passphrase, no TPM2 slot | Data is unrecoverable. Reinstall and restore from backup. |
| Lost LUKS passphrase, TPM2 still unlocks | Boot normally, then add a new passphrase with `systemd-cryptenroll --password <partition>`. |
| TPM2 unlock fails after firmware/SecureBoot change | Boot with the passphrase fallback, then `sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7+14 /dev/disk/by-partlabel/data-luks` (re-enrolls TPM2 with current PCR values). |
| Failed data disk in btrfs pool | Use the profile-specific btrfs recovery path: `raid1`/`raid10` can be replaced, `raid0` normally requires restore from backup. |
| Lost boot disk but data disks intact | Reinstall base to a new boot disk, unlock/mount existing data pools, restore `/var`/`home` mappings, then re-enable required sysexts with `sudo myosi extension-enable`. |

---

## Choosing a user storage mode

Two storage modes, one implementation. `myosi user-create <name> homed`
creates a systemd-homed record with a per-user LUKS home; the default,
`classic`, creates an ordinary `/etc/passwd` account with a plain home on the
`/home` subvolume and **enables linger**. Both read the same
`/usr/share/myosi/users/<name>.user` identity file, and everything after
account creation — sysext group binding, subuid/subgid allocation — is the
same code, so the two cannot drift.

| | homed | classic |
|---|---|---|
| home encryption | per-user LUKS, opaque to root while locked | pool LUKS only (`data-luks`) |
| unlocks | on authentication | already there at boot |
| TPM2 auto-unlock | **no** — `homectl` has no `--tpm2-device` | yes, via the pool's LUKS |
| lingering user units | start with **no accessible `$HOME`** | work normally |
| rootless quadlets at boot | **cannot work** | work |
| use it for | interactive workstations | servers, headless hosts |

**Pick classic for anything nobody logs into.** A homed home is unlocked *by
authentication*, and there is no TPM2 path, so on a headless host it never
unlocks. That is not a tuning problem:

- rootless podman refuses to start at all without `$HOME` — it fails with
  `cannot resolve <home>`;
- a user quadlet generator runs before any mount, so
  `~/.config/containers/systemd/` is empty at boot and the units in it are
  never generated.

So a headless host running rootless quadlets cannot use homed. And it gives up
less than it looks: `/home` is a subvolume inside the `data-luks` partition, so
a classic home is still encrypted at rest. What homed adds is separation from
*other users and from root*, which is the point on a shared laptop and close to
worthless on a single-admin server.

The image ships no interactive user, and it cannot: `/home` lives on the
data-luks pool, which `systemd-repart` only creates on first boot. So user
creation is a post-install act, done with one command:

```bash
sudo myosi user-create bob                          # server, classic
sudo myosi user-create alice homed 1200 wheel,video # workstation
sudo myosi user-list
sudo myosi user-forget bob                          # stop managing, keep the account
```

`user-create` writes `/etc/myosi/users/<name>.user` and provisions immediately.
`myosi-users.service` then sweeps those records on every boot: creation is
one-shot, while group membership, subuid ranges and linger are re-applied — so
a group that only exists once a sysext is merged still lands on the user
later. That re-application is the only reason a unit exists; the recipe is the
operator interface.

Creating the same name in both modes is refused, in either order — a classic
account over a homed one shadows a home the operator can no longer reach.

The homed home is sized from free space: **a third of what is free on
`/home`, capped at 50 GiB**. The third puts the cap exactly at 150 GiB free,
so any host with that much or more gets the full 50 GiB and smaller pools get
a home proportional to what they have. A flat 50 GiB is not an option — on a
small pool `homectl` refuses the request outright. `MYOSI_HOME_DISK_SIZE`
overrides the calculation.

| free on `/home` | home |
|---|---|
| 20 GiB | 6.7 GiB |
| 60 GiB | 20 GiB |
| 100 GiB | 33 GiB |
| 150 GiB and up | 50 GiB |

---

## Default credentials + auth

| Account | Default password | Notes |
|---------|------------------|-------|
| `root` | `changeme` (sha-512 hash in `/etc/shadow`) | **Console only** — sshd has no password method. Destroy with `passwd -l root` after creating your user |
| interactive user | **none shipped** | create your own post-install with `myosi user-create <name>` |

Hashes are baked into `mkosi.extra/etc/shadow` (sha-512 + fixed salt for reproducible builds). `systemd-sysusers` preserves shipped shadow entries on first boot, so the hash survives user creation.

`sysusers.d` has **no password column** in its format (6 fields: `TYPE NAME ID GECOS HOME SHELL`) — a 7th column triggers `Trailing garbage.` from `systemd-sysusers` and the entry is dropped, verified the hard way during the password-bootstrap refactor. The declarative path for a default root password is therefore the `passwd.hashed-password.root` credential, defaulted in `/usr/lib/credstore/` and overridable from the ESP; `/etc/shadow` ships root **locked** so that credential stays reachable.

**Bootstrap flow on a fresh install:**
1. Log in at the **console** as `root` / `changeme`. (Not over SSH — sshd is publickey-only.)
2. `myosi user-create <you> homed 1000 wheel,video,render,input,kvm` — create the real, properly-named user. See [Post-installation](#post-installation) for the parameters and why the name can't be changed later.
3. Verify `<you>` can log in on another TTY, then `passwd -l root` to destroy the bootstrap credential.

The image ships exactly one known credential, it is unusable remotely, and step 3 removes it. None of this is needed on a host provisioned through the ESP: stage `ssh.authorized_keys.root` and a user credential before the first boot and the console is never involved — see [Configuring a host before its first boot](#configuring-a-host-before-its-first-boot-esp-credentials).

**SSH:**
- Key-only (`PasswordAuthentication no`)
- No authorized keys ship in the public image. sshd reads four sources (`sshd_config.d/50-myosi.conf`): `~/.ssh/authorized_keys`, operator-managed `/etc/ssh/authorized_keys.d/<user>`, a baked `/usr/share/myosi/ssh/authorized_keys.d/<user>` (provide via private `mkosi.local.conf` `ExtraTrees=` overlay), and the `ssh.authorized_keys.<user>` systemd credential.
- Modern crypto only (curve25519, chacha20-poly1305, ed25519, no diffie-hellman-group14)
- `MaxAuthTries 3`, `LoginGraceTime 60`, no X11/UserEnv/UserRC

**sudo:** `%wheel ALL=(ALL) ALL`. `user` is in `wheel`. Prompts for password each `timestamp_timeout=15` minutes.

**Rootless podman:** `/etc/subuid` + `/etc/subgid` bake only the static image-owned identities — `root` at `1500000:200000`, `containers` at `2000000:1000000`. The interactive user is **not** baked (the image ships none, and the name is per-host); `user-provision` allocates it the first free `1000000`-wide gap at or above `100000`, for classic and homed alike.


### Automated first-boot test

`scripts/vm-boot-test.sh <image.raw.zst>` boots an image on an empty disk
and asserts the result, unattended. The `vm-test` workflow runs it when a
release is published, or on demand for any tag.

It exists because an upgraded host cannot answer the questions that matter
here. Directories and SELinux labels persist in `/var` from whatever image
created them, so a running host will happily show you a correct label that
nothing in the *current* tmpfiles.d would produce. Only a disk that has
never booted before tells the truth, and every run starts from a fresh
qcow2 built from the image.

The control channel is SSH, not the console. `tmpfiles.d/myosi.conf`
consumes the `ssh.authorized_keys.root` system credential, so QEMU hands
the VM a throwaway public key at launch via SMBIOS type 11 and the script
gets a real shell — no console scraping, no image changes:

```
-smbios type=11,value=io.systemd.credential.binary:ssh.authorized_keys.root=<base64>
-netdev user,id=n0,hostfwd=tcp:127.0.0.1:<port>-:22
```

It reaches that sshd over a **forwarded TCP port** out of QEMU's user-mode
network. It used to use `AF_VSOCK`, which needed no port, and that broke
twice for reasons that had nothing to do with the image: `/dev/vhost-vsock`
is root-only on a stock runner, and selinux-policy 44.7 denies AF_VSOCK
socket activation outright, so sshd accepted the connection and never wrote
its banner. TCP depends on nothing but the NIC the VM already had, and no
`socat` / `systemd-ssh-proxy` hop. The port is picked free at random per
run, because a fixed one silently hands the run to whatever already answers
there — which is how a stray host sshd once passed itself off as the guest.

`scripts/vm-test-assertions.sh` runs inside the guest and checks SELinux
enforcement and a zero AVC count, the label on every path whose `t` line
was removed, the tmpfiles outcomes including the persistent journal and
the entries that should now be absent, the NoCOW policy, the mounts, the
factory authselect PAM stack (`pam_systemd_home`), the absence of the
bootstrap key on the ESP, and the podman storage split. `systemd-tpm2-setup.service` is allowlisted as a
known first-boot failure so the job reports regressions rather than a
standing red.

Locally: `SB_CERT=keys/boot.crt ./scripts/vm-boot-test.sh build/myosi_*.raw.zst`
enrolls that one cert as PK/KEK/db with `virt-fw-vars` and boots with Secure
Boot; without `SB_CERT` it boots unsigned. `KEEP=1` leaves the VM up.

It enrolls `boot.crt` only, which is all the base image needs — the roothash
travels inside the UKI that `boot.crt` signs. A VM you intend to enable
sysexts on needs `image.crt` in db as well; see *Installing into a VM*.

### Container storage layout

**The image ships no containers configuration at all.** podman runs on its packaged defaults; the only per-host piece is one file in each user's home, provided by `myenv`.

| | graphroot | runroot | comes from |
|---|---|---|---|
| root | `/var/lib/containers/storage` | `/run/containers/storage` | podman defaults |
| rootless `<uid>` | `/var/lib/containers/users/<uid>` | `$XDG_RUNTIME_DIR/containers` | `~/.config/containers/storage.conf` |

```toml
# ~/.config/containers/storage.conf — myenv, linked by `myenv setup-config`
[storage]
graphroot = "/var/lib/containers/users/$UID"
```

Rootless storage is moved out of `$HOME` because homed's idmapped mount maps only the user's own UID — subuid (100000+) writes inside the LUKS home fail `lchown` with `EOVERFLOW` — and because image layers would otherwise grow the encrypted home. `tmpfiles.d` creates `/var/lib/containers/users` `1777` so each user can make its own subdirectory; that line is the only container-related thing the image still ships.

Why per-user rather than a system-wide `rootless_storage_path`, which is the obvious approach:

- **Scope leakage.** With `rootless_storage_path` set and `graphroot` unset, podman 5.8.4 applies the rootless path to *root* as well, expanding `$UID` to `0` — rootful podman silently lands in `users/0` and orphans the real graphroot. Adding `graphroot` fixes that on 5.8.4, but the podman 6 in mybox reportedly breaks rootless outright when a system config sets `graphroot`. Either way the correct file is version-dependent.
- **A user-scope config is not.** Each scope reads an explicit value and nothing is inferred, so the same pair works across podman generations. `$UID` does expand in a user-scope file, so one file serves every host and user.
- **Nothing is lost by living in the home.** Rootless podman cannot run without `$HOME` anyway — it fails with `cannot resolve <home>` — so a locked homed home already rules it out, config file or not.

The cost is real and worth stating: on podman 5.8.4 a user without that file silently stores images in `$HOME/.local/share/containers/storage`, which is exactly what this avoids. On podman 6 it is worse than silent — measured on 6.1.0, a rootless user with no user-scope file inherits the *system* `graphroot` and `runroot`, i.e. `/var/lib/containers/storage` and `/run/containers/storage`, both `0700 root`, and podman fails outright. Fedora 44's vendor `storage.conf` sets `graphroot`, so there the myenv file keeps rootless podman working. Fedora 45 drops `graphroot` from the vendor file (checked in a `fedora:45` container: `driver` lives in `storage.conf.d/00-vendor.conf`, and `storage.rootless.conf.d/` only sets `mountopt = "nodev"`), so the failure no longer occurs there and the myenv file only keeps layers out of the homed `$HOME`.

Two podman behaviours that shaped this, both measured:

- **`/usr/share/containers/containers.conf.d/` is not read.** podman's drop-in tiers are `/etc/containers/containers.conf.d/` and `~/.config/containers/containers.conf` — a file under `/usr/share` is silently ignored. `storage.conf` *does* have a `/usr/share` tier; `containers.conf` has a `/usr/share` file but no `/usr/share` drop-in directory. Anything that needs a `containers.conf` setting must go to `/etc` or the user's home.
- **`[storage.options]` is root-only.** The rootless code path discards every graph-driver option, so `mountopt` and `additionalimagestores` never apply to a rootless store. `[storage.options.pull_options]` is the sole exception.

Defaults inherited by dropping our config: `driver = overlay` (autodetected as overlay on btrfs even with the key absent), `mountopt = nodev,metacopy=on` from Fedora's vendor file — which costs `Native Overlay Diff` — `init = false`, and `compression_format = gzip`. The first is harmless; the rest are the price of carrying no configuration.

**`/var/lib/containers` is deliberately *not* NoCOW.** `nodatacow` implies `nodatasum`, so scrub cannot verify a single byte of it, and it disables compression — measured on a host that had `+C` set: 8.7 G of layers at 0% compression, while the rootless store, which never inherited the flag, compresses 41% (432 M → 178 M). btrfs scopes `nodatacow` to frequent-overwrite workloads (databases, VM images); image layers are written once and read many times. No distribution's packaging sets `+C` here — the only upstream NoCOW policy is systemd's on `/var/log/journal`, and its own comment justifies that by journal files carrying internal checksums, which layer files do not.

The same reasoning retired every other blanket flag. `/var/lib/libvirt` now flags `images/` alone, the scope libvirt itself uses for a btrfs pool. `/var/lib/incus` is not flagged at all: its btrfs driver keeps a subvolume per instance, image and snapshot and takes a snapshot on every launch, so CoW *is* the storage model, and `nodatacow` there costs compression on VM disks as well. `/var/cache` is not flagged either — it is regenerable and holds the most compressible data in `/var`. `/var/tmp` is the only path left with `+C`, because nothing in it outlives the next boot. Flagging a parent to reach its children is the pattern to avoid: `+C` is inherited only by entries created afterwards, which is why libvirt's `swtpm/` came up NoCOW on one host and CoW on another.

`tmpfiles.d` simply has no entry for the path, which sets policy for new files only — a host built when the `+C` line still existed keeps the inherited flag and must be cleared by hand once:

```bash
sudo chattr -C /var/lib/containers /var/lib/containers/cache
sudo chattr -C /var/cache /var/lib/incus
lsattr -d /var/lib/containers /var/lib/containers/cache /var/cache /var/lib/incus
```

Clearing it on a directory only affects files created afterwards; btrfs refuses to flip a regular file that already has extents. Existing layers therefore stay uncompressed until they are re-pulled.

---

## Hardening + tuning shipped in the base

Ported from `myos`, lives in `mkosi.extra/`. Active on every host.

### Kernel / sysctl (`/usr/lib/sysctl.d/50-myosi-performance.conf`)

| Knob | Value | Why |
|------|-------|-----|
| `vm.max_map_count` | 2147483642 | Wine/Proton games (Star Citizen, Tarkov, CS2) |
| `vm.swappiness` | 180 | zram-first; aggressive swap-to-zram |
| `vm.vfs_cache_pressure` | 50 | Keep more dir cache in RAM |
| `vm.watermark_scale_factor` | 500 | Aggressive reclaim |
| `vm.dirty_bytes` / `vm.dirty_background_bytes` | 256M / 128M | Predictable writeback |
| `vm.page-cluster` | 0 | Lower swap latency |
| `vm.compaction_proactiveness` | 0 | Don't burn CPU compacting |
| `fs.inotify.max_user_watches` | 524288 | IDEs, build tools |
| `fs.inotify.max_user_instances` | 8192 | Containers |
| `fs.file-max` | 2097152 | Servers, many containers |
| `net.core.default_qdisc` | `fq` | BBR companion |
| `net.ipv4.tcp_congestion_control` | `bbr` | Lower latency |
| `net.ipv6.conf.all.use_tempaddr` | 2 | IPv6 privacy extensions |
| `net.core.{r,w}mem_max` | 16777216 | VM networking buffers |
| `net.netfilter.nf_conntrack_max` | 262144 | Many concurrent flows |
| `kernel.sched_*` | tuned | Desktop responsiveness (EEVDF) |
| `kernel.nmi_watchdog` | 0 | ~1% CPU saving |
| `kernel.split_lock_mitigate` | 0 | Gaming perf |
| `kernel.unprivileged_userns_clone` | 1 | Required for Flatpak, podman |
| `kernel.printk` | `3 3 3 3` | Quiet console (no LUKS-prompt spam) |
| `kernel.kptr_restrict` | 2 | Hide kernel pointers from non-root |
| `kernel.dmesg_restrict` | 1 | dmesg root-only |
| `net.ipv4.ip_unprivileged_port_start` | 53 | Lets users bind 53+ (DNS, ssh-on-53) |

### zram (always-on, `/etc/systemd/zram-generator.conf`)

```
[zram0]
compression-algorithm = zstd
zram-fraction = 1.0       # device size = RAM size
max-zram-size = 16384     # capped at 16 GiB
```

`systemd-zram-generator` is a generator, not a service — runs every boot. No `systemctl enable` needed. Verify with `swapon --show`.

### I/O schedulers (`/usr/lib/udev/rules.d/60-ioschedulers.rules`)

| Device class | Scheduler |
|--------------|-----------|
| SSD + NVMe + eMMC SSD | `kyber` |
| HDD + SD card | `bfq` |
| virtio guest disks (`vd*`) | `mq-deadline` |
| loop devices | `none` |

### Laptop power policy (`/usr/libexec/myosi/power-tune`)

Ships in the base image and costs nothing on hosts that are not laptops:
`myosi-power-tune.service` carries
`ConditionPathExistsGlob=/sys/class/power_supply/BAT*`, so the preset enables it
everywhere and systemd skips it — as skipped, not failed — on every desktop,
server and VM in the fleet. A laptop with no GUI is tuned exactly like one with
a compositor; nothing here touches the display (the desktop sysext does that
separately, see [Display refresh rate on battery](#display-refresh-rate-on-battery)).

It runs at boot, on each AC transition (via
`/usr/lib/udev/rules.d/60-myosi-power.rules`, matching `change` events on the
Mains supply only — the battery emits one per capacity tick and would otherwise
restart the unit every few seconds), and on resume
(`/usr/lib/systemd/system-sleep/myosi-power-tune`, because the ACPI AC driver
only emits a change uevent when the state actually differs, so unplugging while
suspended is not guaranteed to reach the udev rule).

The boot run waits for `power-profiles-daemon` so `powerprofilesctl` has
something to talk to, and upstream orders PPD `After=multi-user.target`. With
default dependencies, `WantedBy=multi-user.target` also ordered the target after
power-tune, which closed a cycle: systemd dropped jobs to break it on every boot,
the boot run never happened, and the host stayed `degraded`. The unit therefore
sets `DefaultDependencies=no` and restates the parts it needs
(`After=basic.target`, `Conflicts=`/`Before=shutdown.target`).

Every knob is a generic kernel ABI and every write is skipped when the file is
absent, so the same script covers Intel and AMD, any cpufreq driver, and any
vendor's charge-threshold implementation:

| Knob | AC | Battery | Portability |
|------|-----|---------|-------------|
| `powerprofilesctl` profile | `balanced` | `power-saver` | optional; desktop profile only |
| `cpufreq/scaling_max_freq` | 100% of `cpuinfo_max_freq` | 50% | every cpufreq driver |
| `energy_performance_preference` | `balance_performance` | `power` | intel_pstate, amd_pstate |
| `scaling_governor` (EPP fallback) | `schedutil`/`ondemand` | `powersave` | chosen from `scaling_available_governors` |
| PCI `power/control` | `auto` | `auto` | every PCI device |
| `charge_control_end_threshold` | 80 | 80 | ASUS, ThinkPad, Dell, ... |

Two deliberate choices worth not undoing:

- **`scaling_max_freq`, not `intel_pstate/max_perf_pct`.** The percentage knob is
  Intel-only. The frequency ceiling exists on every cpufreq driver and is
  honoured under intel_pstate+HWP, which is the case where a generic knob would
  most plausibly have been ignored.
- **PCI runtime PM is `auto` on AC too.** Pinning devices `on` while plugged in,
  the way TLP does, is actively harmful on a hybrid-graphics laptop: `on`
  forbids runtime suspend, so it resumes a discrete GPU the driver had correctly
  put to sleep and holds it awake for as long as the machine is docked.

Host overrides go in `/etc/myosi/power.conf` (sourced by the script, lands in
the `/etc` overlay upper): `BATTERY_MAX_FREQ_PCT`, `BATTERY_EPP`, `AC_EPP`,
`CHARGE_END_THRESHOLD`.

#### Not shipped: PCIe ASPM

`pcie_aspm.policy=powersave` is deliberately **not** on the base cmdline. It can
only be set there — `lockdown=integrity` makes
`/sys/module/pcie_aspm/parameters/policy` reject runtime writes ("Operation not
permitted"), and the per-device `link/l1_aspm` knob is not exposed on the
kernels this ships. The cmdline is baked into one signed UKI shared by the whole
fleet, so there is no way to scope it to laptops: it would be a global,
unmeasured change to satisfy one host class. Add it per build instead, in
`mkosi.local.conf`:

```
[Content]
KernelCommandLine=pcie_aspm.policy=powersave
```

`powersupersave` additionally enables the deep L1.1/L1.2 substates and saves
more, at the risk of dropping marginal devices off the bus.

#### Reference measurements (one host)

Hardware-specific and recorded only to calibrate expectations — an ROG Strix
Scar 18 (i9-14900HX, 2560x1600 240 Hz mini-LED, 64 GB, dual NVMe), paired A/B
at fixed conditions:

| Change | Effect |
|--------|--------|
| Backlight 100% -> 30% -> 1% | 40.7 W -> 28.5 W -> 23.8 W |
| PCI `power/control=auto` | -1.8 W idle |
| 240 Hz -> 60 Hz | -1.5 W idle |
| CPU ceiling 100% -> 40% | package 29.1 W -> 24.3 W under all-core load |
| CPU ceiling 30% + `EPP=power` | package 29.1 W -> 18.1 W under all-core load |

The backlight dominates everything else combined, and the policy above moves
idle draw by roughly nothing on that machine — its idle CPU is already ~4 W.
What it buys is the ceiling under load, where the same host pulls 45-100 W, and
the charge threshold. On a class of laptop with a less extreme panel the
balance is different; measure before assuming.

Two things that look like levers on that hardware and are not: RAPL package
limits (`constraint_0_power_limit_uw` reads back as written and enforces
nothing) and the `asus-armoury` PPT attributes. Both are vendor-firmware
dependent, which is the reason neither appears in the script.

### Display refresh rate on battery

The desktop sysext ships `myosi-display-refresh-rate.service`, a user unit that
niri's session wants (`niri.service.d/50-myosi-desktop.conf`). It lowers the
laptop's built-in panel to its lowest usable refresh rate on battery and
restores the previous mode on AC. niri itself only has a static `mode`, so
nothing else does this.

- **Which screen:** outputs named `eDP-*`, `LVDS-*` or `DSI-*`, the connector
  names the kernel gives built-in panels on every GPU driver. External monitors
  are never touched. Hosts with no `BAT*` skip the unit, so desktops and
  servers are unaffected.
- **Which rate:** the lowest refresh rate at the panel's current resolution that
  is at least `BATTERY_MIN_REFRESH_HZ` (48). A single-rate panel is left
  alone.
- **What AC restores:** the mode that was active before the first lowering,
  kept in `$XDG_RUNTIME_DIR/myosi-display-refresh-rate/`. The niri config
  therefore stays authoritative, and logging in on AC changes nothing.
- **When it runs:** at session start and on every `power_supply` udev event
  whose AC state differs, plus a recheck every 60 s. The recheck covers an
  unplug while suspended, which the ACPI AC driver does not always report, and
  a niri config reload, which forgets temporary modes.

Overrides go in `/etc/myosi/power.conf`, the file `power-tune` already reads:
`BATTERY_MIN_REFRESH_HZ` and `INTERNAL_OUTPUT_PATTERN`.

Check it on a laptop: `niri msg outputs` shows the current mode, and
`systemctl --user status myosi-display-refresh-rate`
shows the unit. Measured on the reference host above, 240 Hz -> 60 Hz is
-1.5 W idle.

### Other base configs

| File | Effect |
|------|--------|
| `/usr/lib/modprobe.d/kvm.conf` | `kvm halt_poll_ns=400000` — VM latency |
| `/etc/security/limits.d/memlock.conf` | 2GB memlock (PipeWire, Wine, containers) |
| `/etc/systemd/system.conf.d/10-timeout.conf` | `DefaultTimeoutStopSec=15s` — fast shutdown |
| `/etc/profile.d/editor.sh` | `EDITOR=VISUAL=nvim` |
| `/etc/profile.d/gpg.sh` | `GPG_TTY` for ssh / tty agent |

### Kernel command line (baked into the signed UKI)

Built from `mkosi.conf` `KernelCommandLine=`. Highlights:
- `rd.systemd.verity=1` + `systemd.verity_root_options=panic-on-corruption,restart-on-corruption`
- `systemd.image_policy=root=signed:var=encrypted:=ignore` + `systemd.image_filter=root=root-*:var=data-*`
- `systemd.gpt_auto=0 rd.systemd.gpt_auto=1` — gpt-auto runs only in the initrd, where it finds the verity root. After `switch_root` it only offered mounts the explicit units own, and it failed the image policy on every boot. Keep the order: `rd.*` keys are read only in the initrd, and the last key wins.
- `rd.luks.options=key-file=/usr/share/myosi/keys/data.key,discard` + `rd.luks.timeout=120`
- `lockdown=integrity module.sig_enforce=1 init_on_alloc=1 init_on_free=1 slab_nomerge`
- `mitigations=auto,nosmt page_alloc.shuffle=1 randomize_kstack_offset=on vsyscall=none debugfs=off`
- `selinux=1 enforcing=1`
- `systemd.unified_cgroup_hierarchy=1 cgroup_no_v1=all`
- `iommu=pt intel_iommu=on` — `iommu=pt` sets the passthrough domain type on both vendors, Intel needs `intel_iommu=on`, and AMD-Vi enables itself from IVRS (it rejects `amd_iommu=on` outright)
- `module_blacklist=nouveau,nova_core,iTCO_wdt,iTCO_vendor_support,sp5100_tco` — single source of truth for "this module never loads" policy. UKI cmdline is the canonical home; modprobe.d files inside sysexts carry MODULE OPTIONS only.
- `transparent_hugepage=madvise`
- Verbose boot: no `quiet`, `loglevel=4`, `rd.systemd.show_status=true systemd.show_status=true`, `console=tty0` only (qemu adds `console=ttyS0` via mkosi.local.conf)
- `audit=0` (SELinux covers most of it)

---

## Cheat sheet

### Dev host (`just` recipes — build, test, install)

```bash
# Build
just keys-generate                   # one-time signing keys + OVMF varstore
just build                           # base + all sub-images (incremental)
just clean

# Test
just vm                              # full chain in qemu OVMF (+SSH via `mkosi ssh`)
just vm virt desktop                 # same, with locally-built sysexts injected
just nspawn                          # mkosi-managed nspawn boot (no UKI/verity/LUKS)

# Install (same script, target is whatever block device — USB or internal)
just install /dev/sdX                # boot USB from repo build
just install /dev/nvme0n1            # internal disk, auto-pick image
just install /dev/nvme0n1 /dev/sdb   # clone the booted USB onto NVMe
```

### Deployed host (`myosi` — operate)

The `myosi` wrapper only handles **myosi-specific orchestration**: sysupdate (GitHub releases), sysext feature management, and the install script. Everything else (LUKS keyslots, btrfs subvols, snapshots, portable services, credentials) is run with the upstream tool directly — see the post-install runbook (under Installing to real hardware) for the manual commands.

The wrapper scans `/usr/share/myosi/just/` (base modules `00-update.just`, `10-extensions.just`, `15-security.just`, `20-etc.just`, `25-network.just`, `30-users.just`, `40-install.just`) and any sysext-provided `*.just` modules at every invocation, emitting a transient justfile in `/run/myosi/`. Sysexts can add their own operator commands without the base image knowing about them. Run `myosi --list` to see what's currently available.

```bash
sudo myosi extension-enable   NAME [VERSION]   # enable a sysext feature
sudo myosi extension-disable  NAME             # disable a sysext feature
sudo myosi extension-list                      # installed + active sysext
sudo myosi update                              # stage base + sysexts + machines (systemd-sysupdate)
sudo myosi update --refresh                    # …plus live sysext refresh
sudo myosi status                              # update + sysext state
sudo myosi vacuum                              # remove old generations
sudo myosi security-check                      # LUKS, password and /etc finalization
sudo myosi bridge-create      [--iface=IF]     # LAN bridge br0 for guests (step 3j)
     myosi bridge-status                       # bridge, slaves, address
sudo myosi bridge-delete                       # remove it, restore the plain iface
sudo myosi install             /dev/sdX [SRC]  # write a release to disk
```

Day-2 ops use upstream tools directly:

```bash
# LUKS keyslot management — see the post-install runbook
sudo cryptsetup luksAddKey --key-file /usr/share/myosi/keys/data.key \
    /dev/disk/by-partlabel/data-luks                       # add passphrase
sudo systemd-cryptenroll --wipe-slot=tpm2 \
    /dev/disk/by-partlabel/data-luks                       # remove TPM2

# btrfs pool — see Filesystem maintenance
sudo btrfs filesystem show /var
sudo btrfs balance start -dconvert=single -mconvert=raid1 -sconvert=raid1 /var

# Snapshots — see Snapshots + rollback
sudo btrfs subvolume snapshot -r /home /home/.snap/<name>

# Factory-reset (wipes /var subvol contents — keeps verity root + sysexts)
sudo systemd-repart --can-factory-reset && sudo systemctl start factory-reset.target

# Portable services
sudo portablectl attach <image>
sudo portablectl list

# Encrypted system credentials
sudo systemd-creds encrypt --name=<name> - /etc/credstore.encrypted/<name>
sudo systemd-creds list
```

### Deployed host (native tools — day-2 ops)

Use the myosi wrapper for private-release updates. Use standard Linux tools for snapshots and inspection.

```bash
# Stage latest GitHub release through local sysupdate cache
sudo myosi update
sudo reboot

# Optional live sysext activation without rebooting the running root
sudo myosi update --refresh

# Snapshots (raw btrfs, /var and /home are btrfs)
sudo btrfs subvolume snapshot -r /var  /var/.snap/before-rebuild
sudo btrfs subvolume snapshot -r /home /home/.snap/pre-backup
sudo btrfs subvolume list /var | grep .snap/

# Active sysexts
sudo systemd-sysext list
```

---

## Troubleshooting

### Black screen on hardware after selecting the myosi boot entry
- `console=tty0` must be the LAST `console=` on the kernel cmdline so the initrd LUKS passphrase prompt is visible on the laptop display. With `console=ttyS0,...` last, systemd renders prompts only on the serial port. Fixed in `mkosi.conf`; reflash if you've kept an older image.
- If the cmdline still has `quiet loglevel=3`, kernel boot messages are suppressed — at the sd-boot menu press **`e`** and remove `quiet` to see why it's stuck.

### `myosi-data-attach.service` fails during boot
- The initrd needs `/dev/mapper/data` unlocked before `switch_root` because both `/sysroot/var` and `/sysroot/etc` are btrfs subvolumes on it. Check:
  - The root disk has exactly one DPS `Type=var` partition.
  - `/usr/share/myosi/keys/data.key` exists in the initrd (or a TPM2/passphrase keyslot is enrolled).
  - `systemd-repart.service` completed successfully or exited with the whitelisted no-free-space code.
  - `StandardOutput=journal+console` on the service ensures errors reach the framebuffer — check `journalctl -b` from an emergency shell.

### `myosi security-check` says the bootstrap key still unlocks
- That is the expected state until the host is finalized. Add a passphrase and/or TPM2 slot, then kill slot 0 (step 3d). The bootstrap key ships in every **public** release artifact, so a host that still accepts it is not meaningfully encrypted. Finish with `sudo cryptsetup luksKillSlot /dev/disk/by-partlabel/data-luks 0`, verify with `sudo myosi security-check`, and reboot.

### `sysroot-etc.mount` unmounted by initrd-cleanup isolate
- `initrd-cleanup.service` runs `systemctl --no-block isolate initrd-switch-root.target` seconds before the pivot. Without `IgnoreOnIsolate=yes`, the mount is stopped and the kernel pivots into an empty `/etc`. Both `sysroot-.etc.mount` and `sysroot-etc.mount` set it, and ordering is maintained by the explicit `After=` chain from `myosi-data-attach.service`.

### `/dev/mapper/data` or `/var` is only ~240 MiB after install
- The data partition should grow in the initrd before pivot. If it stays tiny, inspect `journalctl -b -u systemd-repart.service -u myosi-data-attach.service` from the failed boot or emergency shell.

### `mokutil --import` rejects `/usr/share/myosi/keys/{boot,image}.crt` with `not a valid x509 certificate in DER format`
- mokutil only accepts DER. Recent builds ship both `.crt` (PEM) and `.der` (DER) — use `sudo mokutil --import /usr/share/myosi/keys/{boot,image}.der`. On older builds: `sudo openssl x509 -in /usr/share/myosi/keys/boot.crt -outform DER -out /tmp/boot.der` (the base image now ships `openssl`), same for `image`.

### `/usr/share/myosi/keys/` is empty
- `BuildSources=keys` without an explicit destination flattens `./keys/` into `$SRCDIR/` instead of `$SRCDIR/keys/`, so `mkosi.postinst`'s cert-copy step silently no-ops. Fixed by `BuildSources=keys:keys`. Rebuild + reflash.

### Sysexts fail to merge with a verity signature error
- The kernel has no trusted `image.der`. Enroll `/efi/keys/image.der` into firmware db, or MOK-enroll `/usr/share/myosi/keys/image.der` with `mokutil --import`. Reboot, then verify with `sudo keyctl list %:.platform` and `sudo keyctl list %:.machine`. Unsigned sysexts are possible by changing `mkosi.shared/sysext.conf` from `Verity=signed` to `Verity=yes`, but then you keep Merkle-tree integrity without the PKCS#7 authenticity check.

### `niri-session` starts but nothing is drawn (kmscon console)
- With the desktop sysext you normally log in on tty1 through greetd, which starts niri itself; this applies when you start niri by hand from a kmscon console on tty2 or above. kmscon holds DRM master on every GPU for as long as its tty is shown, so a compositor started straight from a kmscon login gets `Device or resource busy` on `/dev/dri/card*` and runs with no outputs. Start it through kmscon's own wrapper, which releases DRM master first and restores the console when the compositor exits: `kmscon-launch-gui niri-session`. If a failed start left `niri.service` running, `niri-session` refuses with "A niri session is already running": `systemctl --user stop niri.service` first. With a second monitor attached kmscon draws one terminal sized for the larger display, so the smaller one is cropped; unplugging it restores the full console.

### Login as `root` rejects `changeme` (nspawn)
- nspawn was launched with `--read-only` instead of `--volatile=overlay`. Without overlay, `/etc/shadow` is RO and systemd-sysusers can't write the hash. Re-launch with `--volatile=overlay`.

### There is no user to log in as after install
- Expected — the image ships none. Log in at the **console** as `root` / `changeme` and create yours with `homectl create`; see [Post-installation](#post-installation). SSH won't work for this: sshd is publickey-only, so the bootstrap password is console-only by design.

### `myosi extension-enable` doesn't add me to `libvirt` / `incus-admin`
- Group binding is driven by declared records. If `/etc/myosi/users/*.user` is empty, `myosi-users.service` logs "no identities declared" and binds nobody, even though `/usr/share/myosi/user-groups.d/*.conf` exists. Create a record for your user (`sudo myosi user-create <you> ...`). A live `myosi extension-enable` also re-binds via the sysext refresh chain, but group changes only apply at next login — so log out and back in. Verify with `sudo myosi user-list` and `journalctl -u myosi-users.service`.

### `systemd-nspawn --image=` fails with "Failed to load Verity signature partition: No data available"
- Host kernel `.platform` keyring doesn't trust our `image.crt`. Expected on test hosts. Use the loop-mount + `--directory` + `--volatile=overlay` path documented above.

### `Failed to start sshd.service` in nspawn
- nspawn-specific. sshd-keygen needs entropy + TPM; nspawn doesn't expose them. Real hardware boot works.

### `podman: overlay is not supported over overlayfs`
- nspawn artifact. Root is mounted as overlay, podman storage default driver can't stack. Real `/var/lib/containers` (btrfs) works.

### `mkosi.images/nvidia*` builds fail with cascading `va_list unknown type` / `dma_is_direct implicit declaration` errors
- Looks like an upstream source incompatibility, isn't. mkosi's postinst sandbox runs `chroot $BUILDROOT rpmbuild ...` without propagating `/dev` (real char devices) or `/proc`. NVIDIA's `nvidia-kmod` conftest probes redirect gcc stderr into a generated `macros.h`; without a real `/dev/null` the redirect lands on garbage and every downstream compile blows up. Fixed by bind-mounting `/dev` + `/proc` into the buildroot via `mkosi.shared/kmod-build.sh` (`kmod_exec` wrapper) before `chroot rpmbuild`. Both branches now build cleanly against kernel 7.0.10-201.fc44 — myos's bootc build never hit this because podman provides real device nodes.

### Hybrid laptop: the NVIDIA GPU never suspends (`Runtime D3 status: Not supported`)
- Check `cat /proc/driver/nvidia/gpus/*/power`. A working hybrid laptop reads `Runtime D3 status: Enabled (fine-grained)` and `Video Memory: Off` once the GPU is idle, and `/sys/bus/pci/devices/<bdf>/power/runtime_status` reads `suspended`. `Not supported` or `Disabled by default` with `runtime_status` stuck on `active` means the GPU draws a few watts for as long as the machine is on, and blocks S0ix.
- Cause on kernel 7.3 with an open-module driver older than `620.85.02`: the probe thread opens `/sys/bus/pci/devices/<bdf>/config`, and since 7.3 kernel threads start in an empty root, so the open fails with `-ENOENT` and the driver silently turns runtime D3 off. Nothing is logged. The sysext, the firmware and the modprobe options are not involved. Fixed upstream in `620.85.02` ([open-gpu-kernel-modules#1507](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1507)), which stops reading that file. Rebuild the `nvidia` sysext, release, update, reboot.
- Nothing in the repo pins the driver: a build installs the newest `akmod-nvidia` that RPM Fusion's stable repo advertises when it syncs metadata. A driver reaches that metadata days after it is built, so a release cut right after one can still ship the previous version (`2026.12.08.01` shipped `620.73.04`; `620.85.02` was in the stable metadata by 11 Dec). Before tagging, confirm the build log's `akmod-nvidia` line, or `curl -s https://download1.rpmfusion.org/nonfree/fedora/updates/45/x86_64/repodata/repomd.xml` then the `primary` file it names, shows `620.85.02` or newer. The build log also prints the version as `Building nvidia sysext`. Do not enable `nvidia-persistenced` on a laptop: with UVM persistence mode it keeps the GPU out of runtime D3.
- Release check on every hybrid laptop before publishing: with nothing but the compositor running, `grep -E 'Runtime D3|Video Memory' /proc/driver/nvidia/gpus/*/power` shows `Enabled (fine-grained)`, and `power/runtime_status` of the GPU is `suspended` after a few seconds idle. `nvidia-smi` wakes the GPU for the query and it suspends again.
- Workaround on an older driver: unbind and bind the GPU from a normal process after the module loads, which makes the probe run in a process context. Not shipped.
- `NVreg_DynamicPowerManagement=0x02` stays set by `nvidia-build.sh`. With an explicit value the driver does not set `power/control=auto` itself; the `80-nvidia-pm.rules` udev rule and `myosi-power-tune` do.

### OpenZFS sysext doesn't compile after a kernel/Fedora bump
- OpenZFS upstream typically trails new kernels by 2-6 weeks. The build script uses an upstream-tarball flow (`mkosi.shared/zfs-build.sh`) and picks the version itself: the newest stable release whose META `Linux-Minimum`..`Linux-Maximum` covers the image kernel's major.minor. The build log prints it as `Building zfs sysext: zfs=<version> kver=<kernel>`. When it fails with `No stable OpenZFS release declares support for kernel`, upstream has not caught up yet. Recovery paths:
  - **Wait for OpenZFS** to publish a release covering the kernel, then re-run the build. No change needed.
  - **Pin `ZFS_VERSION`** (for example `ZFS_VERSION=2.4.4`) to skip the lookup and build a specific release, including one that works despite its META.
  - **`ZFS_BUILD_OPTIONAL=1`**, which makes `dnf install`, tarball fetch, configure, and rpmbuild failures non-fatal (empty sysext stub, exit 0). Not set in CI: base + sysext transfers share one sysupdate generation, so a release missing the zfs asset is invisible to every host with the zfs feature enabled. CI currently leaves `Dependencies=zfs` out of `mkosi.local.conf` instead; re-add it once OpenZFS supports the kernel.

### `just build` from distrobox errors `"You must run systemctl inside a container!"`
- A symlink from `distrobox-host-exec` to `systemctl` was misdirecting. Remove the symlink; mkosi calls real systemd via `distrobox-host-exec systemctl`.

### Image too large (~17 GB compressed)
- Was caused by `mkosi.extra/usr/lib/repart.d/90-data.conf SizeMinBytes=16G`. Fixed in v0.1+: now `SizeMinBytes=256M` and no `SizeMaxBytes`, so the data partition grows to fill disk on first boot. The compressed image is well under the old 17 GB; exact size depends on the baked profile set (containers/virt are baked today).

---

## Key decisions (FAQ)

**Why mkosi instead of bootc?**
mkosi composes signed disk images directly from upstream systemd primitives — repart, sysext, sysupdate, ukify, dm-verity, LUKS2. No ostree, no composefs, no rpm-ostree. The full A/B + signing model lives in plain `.conf` files. Easier to reason about, audit, and rebuild from scratch.

**Why dm-verity + erofs instead of composefs (fs-verity)?**
dm-verity provides partition-level Merkle-tree signing — the whole root data partition is integrity-guarded by one signed root hash. Any block tampering returns I/O error and kills the kernel (`panic-on-corruption`). erofs is RO by design, mmap-friendly, well-compressed, integrates cleanly with verity.

**Why `UnifiedKernelImages=auto` and not `=signed`?**
`=signed` expects a pre-signed UKI at `/usr/lib/modules/<kver>/uki.efi` produced by distribution kernel-install hooks. Those hooks need systemd / `machinectl` / live `/proc` — none of which exist in mkosi's user-namespace sandbox. `=auto` tells mkosi to generate + sign the UKI itself via `ukify`. The output is functionally equivalent (signed PE binary with kernel + initramfs + cmdline).

**Why is `image.key` RSA-4096?**
`boot.key` is RSA-4096 because UEFI SecureBoot tooling expects PE/Authenticode-compatible signatures. `image.key` is separate and signs dm-verity, and sysext image metadata; RSA-4096 is used there too because the dm-verity signature path wraps root hashes in PKCS#7/CMS.

**Why ship `/etc/shadow` and not generate users via sysusers.d?**
sysusers.d `u` type only accepts UIDs in the system range (< 1000). Asking for UID 1000 silently falls back to auto-allocation + locked password + nologin shell. Shipping `/etc/shadow` with the hash works the same way `myos` does in its bootc image. sysusers still creates the user (UID, groups, shell), preserving the shipped hash.

**Why ship baseline config in `/etc/`?**
sshd, sudo, podman, NetworkManager, and firewalld read their active config from `/etc/`. myosi therefore keeps security-sensitive defaults in `mkosi.extra/etc/` as the verity-protected baseline, `mkosi.finalize` snapshots that baseline to `/usr/share/factory/etc`, and that tree is the overlay's lower — so those defaults stay live and keep updating with the image unless this host has explicitly overridden the file. Reusable signed configuration ships as sysexts under `/usr` instead of stacking a confext layer.

**Why `vm.swappiness=180`?**
zram is always-on. Swap pages go to zstd-compressed RAM, not disk. Aggressive swappiness is correct in that regime. Without zram, 180 would thrash to disk; with it, you get effective memory compression.

**Why one base image instead of per-host images like myos?**
A slim signed base + per-host opt-in sysexts means every host runs the same updateable artifact. Per-host images multiply the update + signing surface. Host identity lives in the persistent `/etc` btrfs subvol on `data-luks`; reusable signed configuration ships as additional sysexts under `/usr`.

**Why pasta instead of slirp4netns for rootless podman?**
slirp4netns works but is slow, IPv6-limited, and the legacy default. pasta (passt) is faster (kernel-based packet shuttling), has full IPv6 support, and is already podman's default from 5.x on — myosi configures nothing and gets it. myos pins slirp4netns; podman 6 removes it entirely.

**Why is `/etc` writable when the rest of the root is RO?**
systemd-sysusers, systemd-machine-id-commit, sshd-keygen, NetworkManager, and password changes need writable `/etc` at runtime. myosi gets that from an overlay whose upper is a btrfs subvolume on `data-luks`: writes land in `/.etc/etc`, everything else is read straight from the verity-baked factory tree. Host-owned config should still prefer signed sysexts; local `/etc` edits are for machine-local state and emergency overrides.

**Why is `/etc` an overlay instead of a plain btrfs subvolume?**
A plain subvolume has to be seeded once and is then frozen: files added to `/usr/share/factory/etc` in later images never arrive, changed defaults never apply, and reconciliation depends on an operator remembering to diff after every upgrade. That is not a hypothetical — on this host `/etc/myosi/users/` is absent and `selinux/targeted/contexts/` is stale, because both changed in the factory tree after first boot and nothing carries such changes across. The overlay inverts the default: untouched paths track the image, touched paths stay yours, and the upper is an exact record of the difference.

An earlier overlay attempt was retired, but its problems were all properties of putting the upper at `/var/etc` — `/var` cannot mount before `/etc`, PID 1 pinned `var.mount` open at shutdown, and the upper's SELinux context was cached before the first-boot relabel. Keeping the layers inside the `/etc` subvolume, mounted at `/.etc` in the initrd, removes all three. The remaining cost is real and specific: copy-up is per-file and permanent until reset, so a file touched for any reason stops tracking the image until `myosi etc-prune` or `myosi etc-reset` puts it back — `myosi etc-list` is what makes that visible rather than silent.

**Why does `myosi-data-attach` use `udevadm info` instead of `blkid` for partition metadata?**
`blkid -s PART_ENTRY_TYPE` silently exits 2 on dm-verity-backed partitions — it tries to probe the filesystem layer and aborts before reporting partition-table metadata. `udevadm info --query=property` reads `ID_PART_ENTRY_TYPE`/`ID_PART_ENTRY_NAME` from udev's per-device DB, which is populated at coldplug time from the parent disk's partition table. Since `udevadm settle` runs before partition discovery, the values are always available. The helper also parses the property dump with pure bash (`IFS='=' read`) because mkosi-initrd ships no awk/grep/cut.

**Why does `sysroot-etc.mount` have `IgnoreOnIsolate=yes`?**
`initrd-cleanup.service` runs `systemctl --no-block isolate initrd-switch-root.target` seconds before the pivot. This isolate stops every unit not pulled in by the target. Without `IgnoreOnIsolate=yes`, the mount would be stopped seconds before pivot — the kernel would switch root into an empty `/etc`, SELinux policy load would fail, and pid 1 would freeze. `sysroot-.etc.mount` needs it for the same reason.

**Why isn't `/var` mounted in the initrd?**
Nothing in the initrd phase reads `/var`, so the shipped `var.mount` unit mounts it post-pivot — same lifecycle as `home.mount` and `srv.mount`. All three are explicit units, **not** gpt-auto output: `systemd-gpt-auto-generator` is unreliable on verity-protected installs (systemd 259), so myosi owns every post-pivot mount and pins `Options=` itself (a gpt-auto `var.mount` would use btrfs defaults and lose `compress=zstd:3` + `noatime`). `/etc` is the special case — PID 1 reads `/etc/selinux/config` + `/etc/systemd/system.conf` synchronously at startup, so the mount must fire before pivot.

**Why is there a single install script for USB flashing AND disk install?**
Writing a myosi image to a USB stick and installing it on an internal disk are the same operation: `dd` a full GPT image to a block device. The earlier split between `flash-usb.sh` and `install-to-disk.sh` was duplication. One script (`mkosi.extra/usr/libexec/myosi/install`, shipped into the image at `/usr/libexec/myosi/install` and surfaced as `just install <device> [<source>]`) auto-detects the source (repo `build/`, `/run/myosi-installer/`, or the live disk itself when run inside a booted USB) and writes whatever destination you point at.

**Why are signing certs shipped at `/usr/share/myosi/keys/` in both PEM and DER?**
PEM (`*.crt`) is the canonical OpenSSL-readable form (`openssl x509 -in ... -noout -text`). DER (`*.der`) is what `mokutil --import` requires — the tool rejects PEM with a generic `not a valid x509 certificate in DER format`. `mkosi.postinst` derives the DER once at build time via `openssl x509 -outform DER` so the operator never has to convert anything to enroll a cert. The base image also includes `openssl` for the operator's own conversion needs.

**Why are operator commands at `/usr/libexec/myosi/` instead of `just` recipes?**
Deployed hosts don't have `just`. They don't have the repo. Operator commands that touch host state (extension enable/disable, pool grow, MOK enroll, data-luks keyslot management) belong on the host, not in the dev workflow. `just` recipes stay in the repo for the dev-host build/test loop; the libexec scripts are the real production interface.

**Why no Nix or Homebrew preinstalled in the base?**
Intentional. `myosi` is an atomic, signed OS — installing arbitrary user-space package managers into the image undermines that. Dev tools live in a distrobox dev container with Nix + Homebrew + Brewfile-managed CLIs. The base ships the minimum for a functional host (fish, neovim, ripgrep, fzf, etc.). Heavier dev workflows enter distrobox.

**Why is the build toolchain a sysext and not base packages?**
Because "add a C compiler" turns out not to be the actual requirement, and satisfying it in the base does not bound. What the base is missing is the whole *devel* half of the distribution: `/usr/include` carries three entries and no libc headers, `/usr/lib64/pkgconfig` is empty, no library ships its unversioned `*.so` symlink, and `binutils`, `make` and `cmake` are absent. A real native build — a Rust crate with a `-sys` dependency, say — trips over all of those, and typically over `ar` and a missing `libz.so` well before it needs a compiler at all. Adding `gcc` pulls `binutils` + `glibc-devel` and fixes two of them; it does nothing for `cmake`, `make`, or the `-devel` package of whichever library the next crate links. That tail has no end, and everything in it would be verity-baked into every host in the fleet, including the ones that will never compile anything.

A sysext is the shape that already exists for exactly this: opt-in per host (`myosi extension-enable devel`), signed and versioned in lockstep with the image, and free for hosts that skip it. Note that `devel` sorts above `desktop` in the sysext layer order, so a `-devel` package that dragged in Fedora's codec-crippled ffmpeg would shadow the desktop sysext's RPM Fusion build — `swap_buildroot_ffmpeg_free` in `sysext_finalize` already catches that and fails the build. See [the codec stack](#the-codec-stack-full-ffmpeg-and-why-it-needs-guarding).

The narrower case — nvim-treesitter shelling out to a literal `cc` to build parsers — does not need this sysext and never did. `zig cc` covers it, because zig bundles its own libc headers and linker in one userspace tarball; that is what `myenv`'s `bin/cc` wraps. Distrobox remains the answer for anything wanting a full `dnf` at hand.

---

## Status + milestones

| Milestone | Status |
|-----------|--------|
| **v1: scaffolding** | ✅ done — slim base + sysexts (desktop, containers, virt, nvidia*); firmware lives in the base; signing infra; transfer defs; install scripts; CI workflow. Earlier drafts shipped per-host confexts as the default; the confext layer has since been retired (single `/etc` overlay), and all reusable signed configuration ships as sysexts under `/usr`. |
| **v1.1: declarative passwd + base hardening** | ✅ done — sysusers + shipped shadow + subuid/subgid + sudo + sysctl + ssh + zram + modprobe + udev |
| **v1.2: writable /etc in real initrd** | ✅ done — cpio sub-image `mkosi.images/initrd/` (Include=mkosi-initrd, bash+cryptsetup+btrfs-progs+util-linux+attr); `myosi-data-attach.service` finds root disk, selects its `Type=var` partition, unlocks as `/dev/mapper/data` (key-file probe → TPM2/passphrase fallback), unlocks `data-N` pool members across ANY disk, scans btrfs; `sysroot-.etc.mount` + `myosi-etc-prepare.service` + `sysroot-etc.mount` then mount the `/etc` subvolume at `/sysroot/.etc` and overlay its layers with the factory tree onto `/sysroot/etc`. `/var` is mounted post-pivot by the explicit `var.mount` unit, same lifecycle as home.mount and srv.mount (gpt-auto is not used — see "Why isn't `/var` mounted in the initrd?"). Uses `udevadm info` for partition metadata (blkid exits 2 on dm-verity partitions). No `/etc/fstab` or `/etc/crypttab` in the sealed root — all unlock/mount declarative. **The `/etc` overlay was retired once (upper at `/var/etc`) in favour of a plain seeded subvolume, then reinstated with its layers inside the `/etc` subvolume mounted at `/.etc` — see "The /etc overlay".**
| **v1.3: signed kernel modules + module blacklist on UKI cmdline** | ✅ done — every `nvidia*.ko` / `zfs.ko` / `spl.ko` signed with `boot.key`; `module_blacklist=` baked into UKI cmdline as the single canonical blacklist source. |
| **v1.4: NVIDIA sysexts working** | ✅ done — both `nvidia` (595.x open, Turing+) and `nvidia-580xx` (580.x proprietary, Pascal/Maxwell/Volta) build cleanly against kernel 7.0.10. Root cause was missing `/dev` + `/proc` in mkosi sandbox chroot, fixed via `mkosi.shared/kmod-build.sh`. |
| **v1.5: OpenZFS sysext via upstream tarball** | ✅ done — `zfs-build.sh` pulls the newest `zfs-${ZFS_VERSION}.tar.gz` supporting the kernel, generates SRPMs with `make srpm-utils srpm-kmod`, rebuilds via `kmod_exec rpmbuild`, signs `zfs.ko` + `spl.ko`. No dependency on zfsonlinux.org/fedora packaging that lags new Fedora releases. |
| **v1.6: fleet-keys sysext baked into base** | ✅ done (since retired — the public repo ships no keys; see SSH hardening section) — `/usr/lib/extensions/fleet-keys_VER_ARCH.raw` ships in the verity-protected root for first-boot SSH; sysupdate rotations land in `/var/lib/extensions/` and win precedence. Originally shipped as a confext; reworked as a sysext that drops `authorized_keys` under `/usr/share/myosi/ssh/authorized_keys.d/` and is read by sshd via an `AuthorizedKeysFile` token. |
| **v1.7: prerelease versioning + bare tags** | ✅ done — `YYYY.MM.DD.NN` for stable, `-rc.N` / `-beta.N` / `-alpha.N` for prereleases. No `v` prefix anywhere — filenames + tags identical. CI workflow `prerelease` input validates `(alpha|beta|rc)\.N`. |
| **v1.8: locked root + bootstrap via user sudo** | ⬅️ superseded — this shipped `root:!locked` plus a default `user`/`changeme`. Reversed once the repo went public: a generic `user` is unrenameable (no `homectl rename`), so the image now ships **no** interactive user and a **console-only** root bootstrap instead. See [Post-installation](#post-installation). |
| **v1.9: incremental build mode** | ✅ done — `just build` runs `mkosi -fi` for fast local iteration; `just build full` runs `mkosi -ff` for clean releases; CI workflow pinned to full. |
| **v2: real-hardware install** | ⬜ pending — dd → USB → install → boot a sacrificial target |
| **v3: sysupdate end-to-end** | ✅ done — `systemd-sysupdate` fetches straight from the public GitHub release (`url-file` + `SHA256SUMS`); base + enabled sysexts update as one atomic generation, machines as a separate component. |
| **v4: TPM2 enrollment + dual SecureBoot validation** | ⬜ pending |
| **v5: fleet rollout** | ⬜ pending — replace `myos` on remaining hosts |
| **v6: public artifact store decision** | ✅ resolved — the repo is public; GitHub Releases IS the artifact store, consumed natively by sysupdate (`releases/latest/download/` + manifest). The `gh`-backed cache fetcher is retired. |

---

## See also

- **Design notes — current model** section below — image shape, first-boot credentials, portable services
- **Signing keys** appendix below — key generation + rotation runbook
- **Multi-disk storage runbook** appendix below — manual install + multi-disk patterns
- `myos` — sibling bootc project (private myenv repo; being superseded by myosi)

---


---

# Build + test (developer / contributor)

The build and qemu-test workflow lives at the end of this README to
keep the operator-facing install / configure / troubleshoot path up
front. Only needed if you're rebuilding myosi from source.

## Quickstart — developer (local build)

```bash
# One-time setup
cd myosi
just keys-generate       # creates keys/{boot,image}.{key,crt}

# Build everything (base + sysexts)
#
# Two modes:
#   just build           → dev/incremental (default) — `mkosi -fi build`. Reuses
#                          cached sub-image final trees from mkosi.builddir/;
#                          only postinst-touched sub-images actually re-run.
#                          ~3-5 min when only one sub-image changed.
#   just build full      → clean rebuild — `mkosi -ff build`. ~25-40 min on
#                          8-core, 16G RAM. CI / release always uses full.
just build
just build full

# There is no `build-sub`. mkosi -C standalone sub-image builds don't
# inherit top-level Validation/BuildSources/Dependencies, so they fail.
# Iterate via top-level `just build`; incremental mode makes per-sub-image
# rebuild loops cheap.

# Package sets are declared directly in mkosi.conf.d/ files.
# Runtime repart definitions live once in mkosi.extra/usr/lib/repart.d/ and are copied into the initrd via ExtraTrees.

# Wipe outputs
just clean
```

Outputs land in `build/`. The `_VERSION` suffix is `YYYY.MM.DD.NN` for stable builds — date plus a same-day build counter that auto-increments on each `just build` and resets to `.01` on a new day (e.g. first build of 2026-05-30 = `2026.05.30.01`, second = `2026.05.30.02`). Prerelease builds add a SemVer-style suffix: `YYYY.MM.DD.NN-rc.N`, `-beta.N`, or `-alpha.N` (e.g. `2026.05.30.01-rc.1`). Override the whole version via `MYOSI_VERSION=...`. Counter state lives in `build/.version-counter`.

---

## Quickstart — testing the image

myosi is dm-verity-signed end-to-end. Four test methods, each exercising a deeper layer of the stack. Start with the fastest iteration loop (nspawn), confirm the full boot chain in qemu last.

### Test methods comparison

| Method | Boot chain | dm-verity | LUKS | SSH | Extensions | Typical cycle | Headless |
|--------|-----------|-----------|------|-----|------------|---------------|----------|
| **Offline inspection** | none | no | no | no | yes (structure only) | < 1 min | yes |
| **systemd-nspawn** | none | no | no | no | yes (if bound) | < 2 min | yes |
| **qemu headless (SSH)** | **full** | **yes** | **yes** | **yes** | yes (--runtime-tree) | ~2-5 min | **yes** |
| **qemu interactive (console)** | **full** | **yes** | **yes** | no (unless set up) | yes (--runtime-tree) | ~2-5 min | via tmux |

---

### 1. Inspect raw image contents (offline)

Fastest sanity check. No boot, no kernel, just peek at the filesystem.

```bash
zstd -d build/myosi_*.raw.zst -o /tmp/myosi.raw
sudo losetup -fP --show /tmp/myosi.raw

LOOP=$(losetup -j /tmp/myosi.raw | head -1 | cut -d: -f1)
sudo mount -t erofs -o ro ${LOOP}p2 /mnt/myosi-root

# Verify shipped config
ls /mnt/myosi-root/etc/ssh/sshd_config.d/
cat /mnt/myosi-root/etc/shadow
cat /mnt/myosi-root/etc/os-release       # ID=myosi
# Verify shipped config (no /etc/fstab or /etc/crypttab in sealed root)
ls /mnt/myosi-root/usr/lib/repart.d/
ls /mnt/myosi-root/usr/lib/sysupdate.d/

# Verify the initrd carries the /var + /etc mount units + data-attach
zstdcat build/initrd.cpio.zst | cpio -it 2>/dev/null | grep -E 'myosi-data-attach|sysroot-etc\.mount'

# Cleanup
sudo umount /mnt/myosi-root
sudo losetup -d "$LOOP"
```

---

### 2. systemd-nspawn (userspace smoke test)

Fastest boot. Host kernel shared — **no** UEFI, UKI, dm-verity, or LUKS exercise. Best for iterating on userspace config, sysusers, services, login.

**Why `--directory` not `--image`:** the host kernel cannot validate our verity signature unless `image.crt` is in its `.platform` keyring (populated from UEFI db at boot on installed hosts). We loop-mount the erofs partition manually and point nspawn at the directory.

```bash
# After offline inspection loop-mount above
sudo systemd-nspawn \
    --directory=/mnt/myosi-root \
    --volatile=overlay \
    --boot \
    --machine=myositest \
    --resolv-conf=copy-host
```

`--volatile=overlay` is critical — root mounts read-only from erofs; this adds a tmpfs overlay so `systemd-sysusers` can write `/etc/shadow` and `/etc/machine-id`.

Inside the container:
- Login: `root` / `changeme` (the only shipped credential; no interactive user is created — see "Default credentials" below).

```bash
# Verification
id                                  # uid=1000(user), groups wheel,kvm,...
sudo -l                             # wheel rule
cat /etc/os-release                 # ID=myosi
swapon --show                       # zram0 partition
sysctl vm.swappiness vm.max_map_count fs.inotify.max_user_watches
```

**Known nspawn artifacts (ignore):**
- `sshd.service` fails — no TPM, no /dev/random entropy source in nspawn
- `systemd-homed`, `logind` may fail with `--volatile=overlay`
- `podman: overlay is not supported over overlayfs` — nspawn root is overlay; real `/var/lib/containers` on btrfs works

---

### 3. QEMU / OVMF (full chain test)

Exercises the complete production boot path: UEFI firmware → shim → sd-boot → signed UKI → dm-verity root → LUKS unlock → `/var` + `/etc` btrfs subvols → switch_root → sysext merge.

Two access modes: **headless via SSH** (no rebuild, works over SSH sessions) and **interactive via console** (rebuild required for autologin).

#### 3a. Prerequisites

- **KVM accessible:** `test -r /dev/kvm && echo yes || echo no`
- **mkosi ≥ 26** (already installed in the dev distrobox)
- **tmux** (if running over SSH — keeps the VM alive when you disconnect)
- Image already built: `ls build/myosi_*`

#### 3b. Headless boot via mkosi SSH (recommended)

mkosi v26 injects SSH keys at boot via systemd credentials. No rebuild needed — works with the existing signed image. Connect via `mkosi ssh` over AF_VSOCK.

```bash
# One-time: generate SSH keypair for mkosi
mkosi genkey

# Start the VM in a tmux session (survives SSH disconnect)
tmux new -s myosi-vm
mkosi vm --ssh=runtime --cpus=4 --ram=8G
# Ctrl-b d  to detach from tmux
```

The VM boots with full UEFI chain. You'll see serial console output in tmux. On first boot, the LUKS passphrase prompt appears — type a passphrase (it becomes the LUKS key).

Wait for boot to complete (`multi-user.target` reached), then connect:

```bash
# Open a second terminal (or detach tmux first)
mkosi ssh                          # root shell inside the VM

# From inside the VM:
passwd user                   # set user password
su - user                     # switch to user
```

If you need the console directly:
```bash
tmux attach -t myosi-vm            # reattach to serial console
```

**Verification from SSH:**
```bash
mkosi ssh -- cat /proc/cmdline | tr ' ' '\n' | head -20
# Should show: rootfstype=erofs, rd.systemd.verity=1, lockdown=integrity, ...

mkosi ssh -- systemd-dissect --discover
mkosi ssh -- veritysetup status root
mkosi ssh -- mount | grep -E 'erofs|btrfs'
# Should show:
#   /dev/mapper/root on / type erofs (ro,...)
#   overlay on /etc type overlay (rw,...,upperdir=/.etc/etc)
#   /dev/mapper/data on /var type btrfs (rw,...,subvol=/var)

mkosi ssh -- swapon --show
# Should show: /dev/zram0 partition

mkosi ssh -- systemctl status sshd
# Should be active — real kernel, real TPM, real entropy
```

**Shutdown:**
```bash
mkosi ssh -- systemctl poweroff
# OR from tmux: press Ctrl-a c then type 'quit' at qemu monitor
# OR just kill the tmux window (state is on a tmpfs overlay, not persistent)
```

#### 3c. Interactive boot via console (with autologin)

Useful when you want direct console access without SSH. Requires a rebuild to bake in autologin.

```bash
# Copy local QEMU defaults, then explicitly enable test-only autologin
cp mkosi.local.conf.example mkosi.local.conf
printf '\n[Content]\nAutologin=yes\n' >> mkosi.local.conf

# Rebuild with autologin (~5 min, incremental cache from previous build)
mkosi -f build

# Boot in tmux
tmux new -s myosi-vm
mkosi vm --cpus=4 --ram=8G
```

You'll see the full boot sequence in the terminal, ending at a root shell (autologin on tty1). Set up user password:
```bash
passwd user
```

#### 3d. Injecting sysexts at boot

No rebuild. Stage extensions on the host, bind-mount them into the VM at boot via `--runtime-tree`:

```bash
# Stage extensions from the build directory
VERSION=$(ls build/ | grep -oP '\d{4}\.\d{2}\.\d{2}\.\d{2}' | head -1)
mkdir -p /tmp/myosi-extensions
cp build/desktop_${VERSION}_${ARCH}.raw /tmp/myosi-extensions/
cp build/virt_${VERSION}_${ARCH}.raw    /tmp/myosi-extensions/

# Boot with extensions injected
mkosi vm --ssh=runtime --cpus=4 --ram=8G \
  --runtime-tree=/tmp/myosi-extensions:/var/lib/extensions
```

Then verify from SSH:
```bash
mkosi ssh -- systemd-sysext status
mkosi ssh -- systemd-sysext list
# Should list virt and any other enabled sysexts

mkosi ssh -- cat /etc/hostname
# Shows the writable /etc overlay hostname (set via hostnamectl)
```

**Signature trust note:** qemu VMs booted with `mkosi vm` use the pre-enrolled OVMF varstore at `keys/OVMF_VARS-enrolled.fd`, which has both `boot.crt` and `image.crt` in db. The kernel picks both up into `.platform` at init (CONFIG_LOAD_UEFI_KEYS), and dm-verity validates root + sysext signatures directly against `.platform`. Signature validation works out of the box for qemu — no manual MOK enrollment needed.

#### 3e. Full verification checklist

After boot, verify each layer of the stack:

```bash
# 1. Kernel command line
cat /proc/cmdline | tr ' ' '\n'
# Expected: rootfstype=erofs, rd.systemd.verity=1, lockdown=integrity,
#           selinux=1 enforcing=1, module.sig_enforce=1, ...

# 2. Root integrity
dmsetup table root | head -1
# Should contain: verity <version> <hash_start> <data_dev> <hash_dev> <data_blk> <hash_blk> ...
veritysetup status root
# Should show:  VERITY    active

# 3. /etc persistent btrfs subvolume
findmnt /etc
# Should show: /etc  overlay  overlay  rw,...,upperdir=/.etc/etc

# 4. /usr read-only
findmnt /usr
touch /usr/test 2>&1
# Should fail: Read-only file system

# 5. /var + /home on encrypted btrfs
findmnt /var | grep btrfs
findmnt /home | grep btrfs
btrfs subvolume list /var
# Should list the top-level subvolumes: var, etc, home, srv
# (/var/tmp, /var/log, /var/lib/containers are plain dirs inside /var)

# 6. zram active
swapon --show
# Should show: /dev/zram0  partition  ...

# 7. Users and groups
id user
# uid=1000(user) gid=1000 groups=1000,10(wheel),39(video),...

# 8. Hardening sysctl
sysctl kernel.kptr_restrict        # 2
sysctl kernel.dmesg_restrict       # 1
sysctl vm.swappiness               # 180
sysctl net.ipv4.tcp_congestion_control  # bbr

# 9. SSH access (only in qemu, not nspawn)
systemctl status sshd
ss -tlnp | grep :22

# 10. Extensions (if injected)
systemd-sysext list
```

---

### 4. Sysext testing

#### Offline inspection

```bash
sudo systemd-dissect build/virt_*.raw
# Shows: type=sysext, image_id=virt, extension-release metadata

sudo systemd-dissect --list build/virt_*.raw | head -30
# Lists all files in the extension
```

#### In qemu

Inject with `--runtime-tree` at boot. No rebuild, works with signed images, full signature validation.

#### In nspawn

Bind-mount extensions into a running nspawn instance:

```bash
# Stage extensions
mkdir -p /tmp/myosi-extensions
cp build/virt_*.raw /tmp/myosi-extensions/

# Boot nspawn with extensions bound
sudo systemd-nspawn \
    --directory=/mnt/myosi-root \
    --volatile=overlay \
    --bind=/tmp/myosi-extensions:/var/lib/extensions \
    --boot --machine=myositest --resolv-conf=copy-host
```

Inside nspawn, trigger extension merge manually (auto-merge runs at boot but may fail silently because the host kernel `.platform` doesn't trust our `image.crt`). Signature validation is expected to fail in nspawn — the host kernel doesn't trust our `image.crt`.

```bash
systemd-sysext status
systemd-sysext list
journalctl -u systemd-sysext.service
```

---

### 5. Headless workflow cheatsheet

Reference for testing from a headless host over SSH (e.g. a server in distrobox):

```bash
# ── One-time setup ──
mkosi genkey                              # generate SSH keys for mkosi ssh

# ── Boot VM ──
tmux new -s myosi-vm                      # create persistent session
mkosi vm --ssh=runtime --cpus=4 --ram=8G  # boot full UEFI chain
#  → Type LUKS passphrase at prompt (first boot only)
#  → Ctrl-b d to detach

# ── Connect ──
mkosi ssh                                 # root shell via AF_VSOCK
mkosi ssh -- su - user               # user shell
mkosi ssh -- cat /proc/cmdline            # one-shot command
tmux attach -t myosi-vm                   # reattach to serial console

# ── With extensions ──
mkdir -p /tmp/myosi-extensions
cp build/virt_*.raw /tmp/myosi-extensions/
mkosi vm --ssh=runtime --cpus=4 --ram=8G \
  --runtime-tree=/tmp/myosi-extensions:/var/lib/extensions

# ── Journal ──
mkosi journalctl -u systemd-sysext -n 50
mkosi journalctl -b                        # full boot log

# ── Shutdown ──
mkosi ssh -- systemctl poweroff
tmux kill-session -t myosi-vm             # force kill if stuck
```

**Common pitfalls in headless qemu:**

| Symptom | Cause | Fix |
|---------|-------|-----|
| `mkosi ssh` times out | VM still booting, or SSH key not injected | Wait 15-30s after boot; ensure `--ssh=runtime` was passed |
| Console stuck at LUKS prompt | First boot needs passphrase | Attach tmux, type passphrase once |
| `KVM not available` | Running in a container without /dev/kvm | Use `distrobox-host-exec` or run outside distrobox |
| `mkosi vm` exits immediately | Previous build state stale | Run `mkosi clean` then `mkosi -f build` |
| Extensions not merging | Signature validation fails | Expected in nspawn; in qemu auto-enrolled keys should work. Check `journalctl -u systemd-sysext` |
| `ssh: connect to host ... port 22: Connection refused` | Using regular SSH instead of `mkosi ssh` | Use `mkosi ssh` (connects via AF_VSOCK, not TCP) |

---

# Design notes — current model

## Image shape: minimal + first-boot expansion (ParticleOS pattern, 2026.06.08+)

The shipped `.raw.zst` is the **minimal partition layout** (compressed
size depends on the baked profile set; the current base also bakes
containers/virt):
4 partitions — ESP + root-A + verity-A + verity-sig-A. On first boot,
`systemd-repart` in the initrd reads `/usr/lib/repart.d/` (the
8-partition runtime layout baked in via `ExtraTrees=`) and creates
the missing root-B + verity-B + verity-sig-B + data-luks placeholders,
growing data-luks to fill the target disk.

The exact same `.raw` works as USB live boot AND as installed root —
Lennart Poettering's "Fitting Everything Together" image-based OS
pattern. There is no installer-vs-runtime image split, no
`--profile=` flag, and no two-dir minimal/full confusion.

Layout sources:

| Dir | Consumer | Contains |
|-----|----------|----------|
| `myosi/mkosi.repart/` | mkosi auto-discovery at build time | 4 partition defs (ESP + root-A + verity-A + verity-sig-A) |
| `myosi/mkosi.extra/usr/lib/repart.d/` | shipped in the main image and copied into the initrd sub-image via `ExtraTrees=` | all 8 partition defs (build set + root-B + verity-B + verity-sig-B + data-luks) |

The runtime set's first 4 confs must preserve the build set's `Type=`
and `Label=` identity so first-boot `systemd-repart` matches the
existing partitions and no-ops them; CI fails on identity drift.

Earlier 2026-06-07 iterations of this branch shipped two mkosi profiles
(`full` / `minimal`) selectable via `--profile=`. Once the minimal
qemu validation passed end-to-end, the full profile was retired (same
final state after first boot, just a larger artifact).

## systemd-credentials first-boot configuration (2026.06.07+)

First-boot configuration (hostname, root password, SSH keys, LUKS
passphrase) is delivered through systemd-credentials, not interactive
prompts or kickstart files. Two staging directories ship in every
image:

- `/etc/credstore/` — plaintext credentials, owner-root mode 0600.
- `/etc/credstore.encrypted/` — sealed with `systemd-creds encrypt`
  (TPM2 or host-key). systemd-firstboot and sshd read
  whichever variant is present.

Supported credential names and their consumers are documented in
`/usr/share/myosi/credentials/README.cred.example`. The most useful:

| Credential | Consumer | Effect |
|------------|----------|--------|
| `firstboot.hostname` | systemd-firstboot | overrides baked `/etc/hostname` on first boot |
| `passwd.hashed-password.root` | systemd-firstboot | sets root password (`mkpasswd -m sha512crypt`) |
| `ssh.authorized_keys.root` | sshd (`AuthorizedKeysFile` includes `/run/credentials/...`) | adds keys without service restart |

(data-luks unlock does NOT use a credential: the initrd
`myosi-data-attach.service` probes the baked key file at
`/usr/share/myosi/keys/data.key`, then falls through to TPM2/passphrase
via `systemd-cryptsetup`.)

Operators manage credentials with `systemd-creds` directly:

```bash
# Encrypt + install (seal to TPM2 if available, host-key otherwise):
echo 'myhost-01' | sudo systemd-creds encrypt --name=firstboot.hostname \
    - /etc/credstore.encrypted/firstboot.hostname

# Listing and removal:
sudo systemd-creds list
sudo rm /etc/credstore.encrypted/firstboot.hostname
```

ESP-delivered credentials (for the unified USB↔installed flow) work
the same way: drop encrypted `.cred` files into the ESP partition's
`loader/credentials/` directory and systemd-stub will expose them at
boot. Useful for cloning the same `.raw` to multiple hosts with per-
host credentials.

## Portable services support; no confext (2026.06.07+)

myosi ships `systemd-portable` (`portablectl` + `systemd-portabled`)
as the supported mechanism for self-contained service images with
their own `/etc` namespace. Examples: vendored proprietary services
that need a different libc, services that ship internal `/etc`
config and should not bleed into the host overlay.

Operators drive it with `portablectl` directly:

```bash
sudo install -m 0644 /tmp/myservice.raw /var/lib/portables/
sudo portablectl inspect myservice.raw           # signatures, units, content
sudo portablectl attach --enable myservice       # mount + enable units
sudo portablectl list                            # state
sudo portablectl detach myservice                # stop + unmount
```

**confext is dormant by default.** myosi's `/etc` is a persistent btrfs
subvolume the operator owns after first boot. A confext layer would
stack an image-shipped overlay on top of it, and the reconciliation
rules (which side wins on conflict, what survives a confext detach, how
sysupdate phases interact with an overlay swap) would need a design
pass first. `systemd-confext.service` is therefore not preset-enabled —
but also not masked; operators who accept those open questions can
`systemctl enable --now systemd-confext.service`.

Extensions are **sysexts** (`/usr` files), **portable services** (own
`/etc` namespace), or **operator edits to `/etc`** (persistent per-host
config). Nothing else.

---


---

# Multi-disk storage runbook (appendix)

Detailed patterns for joining multiple encrypted disks into either
the existing `/var` btrfs pool or a separate pool. The basic single-
disk install path is covered under **Installing to real hardware**
above; this section adds the multi-disk operator workflows.

## 2. Multi-disk storage layouts

myosi's `/var` is a btrfs filesystem inside one LUKS container. It can be extended into a pool spanning multiple encrypted devices. Or you can create a separate pool mounted elsewhere (e.g. `/mnt/data`) for bulk storage.

No wrapper scripts ship for this — the patterns below use `cryptsetup`,
`systemd-cryptenroll`, and `btrfs` directly. The canonical single-disk
commands live in section 3i (Encrypted btrfs data pool); this appendix
composes them into multi-disk layouts.

### 2.1 Btrfs profile choices

| Profile | Behavior | Capacity | Redundancy | Min disks |
|---------|----------|----------|------------|-----------|
| `single` | Each chunk on one device; allocator picks where | sum | none | 1 |
| `raid0` | Stripe across devices | sum | none | 1 (any change makes it interesting at 2+) |
| `raid1` | Each chunk on 2 devices | sum / 2 | survives 1 disk loss | 2 |
| `raid10` | Stripe of mirrors | sum / 2 | survives 1 disk per mirror | 4 |
| `raid1c3` | Each chunk on 3 devices | sum / 3 | survives 2 disk losses | 3 |
| `raid1c4` | Each chunk on 4 devices | sum / 4 | survives 3 disk losses | 4 |

For mismatched disk sizes (e.g. 1 TB + 2 TB):
- `single` uses every byte; capacity = sum
- `raid0` only stripes up to the smaller capacity, then keeps using just the larger; allocator-dependent — usually suboptimal
- `raid1` capacity = smaller × 2 disks (1 TB usable from 1 TB + 2 TB pair)

### 2.2 Pattern A: extend `/var` with a second NVMe

Hosts with two NVMe drives (e.g. `/dev/nvme0n1` as the primary boot disk and `/dev/nvme1n1` as the second). To extend `/var` so user data lives across both:

```bash
# Boot from primary install (see Installing to real hardware)
# Then on the running system:

# Encrypt the second NVMe with a data-N label (the pattern the initrd
# myosi-data-attach scanner adopts as a pool member) and enroll TPM2
# for unattended unlock — full rationale in section 3i.
sudo wipefs -a /dev/nvme1n1
sudo cryptsetup luksFormat --type luks2 --label data-1 --force-password /dev/nvme1n1
sudo cryptsetup luksOpen /dev/nvme1n1 data-1
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 /dev/nvme1n1

# Add to the /var btrfs pool
sudo btrfs device add /dev/mapper/data-1 /var

# Verify — should show TWO devices in the pool
sudo btrfs filesystem show /var

# Use 'single' profile to keep full usable capacity
sudo btrfs balance start -dconvert=single -mconvert=raid1 -sconvert=raid1 /var
```

Boot persistence: no crypttab needed — the initrd `myosi-data-attach` discovers and unlocks every `data-N`-labeled LUKS container on any disk before `/var` mounts.

### 2.3 Pattern B: separate mirrored data pool for HDDs

Hosts with extra SATA HDDs for bulk storage (e.g. `/dev/sda` and `/dev/sdb`) intended for redundant bulk storage. Mounted at `/mnt/data`:

```bash
# Encrypt each device with a pool-* label (NOT data-N — these disks do
# not gate /var, so they use operator-managed /etc/crypttab instead of
# the initrd scanner) and register it for boot-time unlock:
for D in /dev/sda /dev/sdb; do
    L="pool-$(basename "$D")"
    sudo wipefs -a "$D"
    sudo cryptsetup luksFormat --type luks2 --label "$L" --force-password "$D"
    sudo cryptsetup luksOpen "$D" "$L"
    echo "$L  UUID=$(sudo cryptsetup luksUUID "$D")  none  discard" | \
        sudo tee -a /etc/crypttab
done

# Optional TPM2 enrollment for unattended unlock on each disk
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 /dev/sda
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 /dev/sdb

# Format btrfs raid1 across the mappers, mount via fstab
sudo mkfs.btrfs -L pool -d raid1 -m raid1 /dev/mapper/pool-*
sudo mkdir -p /mnt/data
UUID=$(sudo blkid -s UUID -o value /dev/mapper/pool-sda)
echo "UUID=$UUID  /mnt/data  btrfs  defaults,noatime,compress=zstd:3  0 0" | \
    sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount /mnt/data

# Verify
sudo btrfs filesystem show /mnt/data
```

Per-disk LUKS passphrases can be the same string (easier to remember) or distinct (slightly better blast-radius).

### 2.4 Pattern C: high-performance stripe (any host with 2 NVMes)

For a pure performance setup where you accept the risk:

```bash
# Same encrypt + crypttab + fstab flow as Pattern B, then:
sudo mkfs.btrfs -L fast -d raid0 -m raid1 /dev/mapper/pool-nvme1n1 /dev/mapper/pool-nvme2n1
```

`raid0` doubles read/write throughput at the cost of any single-disk failure destroying the whole pool. Use only for caches, build artifacts, swap-like workloads.

### 2.5 Adding a disk to a pool later

You can always add more disks to either `/var` or `/mnt/data` later:

```bash
# Existing pool (e.g. /var), add a third disk: encrypt with the next
# data-N label (Pattern A flow), then:
sudo btrfs device add /dev/mapper/data-2 /var
sudo btrfs balance start -dconvert=raid1 -mconvert=raid1 -sconvert=raid1 /var   # raise redundancy
# or keep maximum capacity:
sudo btrfs balance start -dconvert=single -mconvert=raid1 -sconvert=raid1 /var
```

Capacity recomputes automatically. `btrfs balance` rebalances live without unmounting.

### 2.6 Removing a disk from a pool

(Manual; no `just` recipe for this — risky enough to justify being explicit.)

```bash
# Move all data off the device
sudo btrfs device delete /dev/mapper/<label> /var

# After completion, close LUKS. For /var pool members (data-N) also
# wipe the header — the initrd scanner adopts any present data-N label
# as a mandatory boot-time pool member. For separate pools, remove the
# /etc/crypttab line instead.
sudo cryptsetup luksClose <label>
sudo wipefs -a /dev/<device>                      # data-N pool member
sudo sed -i "/^<label>/d" /etc/crypttab           # separate-pool device
```

Reboot to confirm the device no longer appears in `/proc/mounts` / `btrfs filesystem show /var`.

## 3. Recovery scenarios

| Scenario | Recovery |
|----------|----------|
| LUKS passphrase lost, no TPM enrolled | Data on that LUKS volume is unrecoverable. Reinstall the affected disk. |
| LUKS passphrase lost, TPM2 enrolled | Boot proceeds (TPM unlocks). Reset passphrase: `sudo systemd-cryptenroll --password <luks-partition>`. |
| New base image update breaks boot | sd-boot boot-counter auto-rolls back after 3 failed boots. Manual: press space at sd-boot menu, pick the previous UKI. |
| One data disk in `/var` raid0 fails | Pool is dead. Mount with `degraded` to attempt rescue, restore from backups. |
| One data disk in `/var` raid1/raid10/raid1c3/raid1c4 fails | Boot with `rootflags=degraded` or add to the new disk's mount options, then `btrfs replace start` onto the new disk. |
| `/etc` drift causing weird state | `myosi etc-list` shows exactly what this host changed; `myosi etc-reset <path>` or `myosi etc-prune apply` hands paths back to the image. |
| SecureBoot toggle invalidates TPM | TPM unlock fails → passphrase prompt. Re-enroll TPM2: `sudo systemd-cryptenroll --wipe-slot=tpm2 <luks> && sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7+14 <luks>`. |

## 4. Verifying a clean install

After all setup steps, sanity checks:

```bash
# Sysext merged
sudo myosi extension-list

# Verity root active
findmnt /
#   Should show /dev/mapper/root or similar with the verity device shown.

# All LUKS volumes unlocked
sudo dmsetup ls --target crypt

# Pool layout
sudo btrfs filesystem show /var

# Boot-counter blessed (no rollback pending)
sudo systemctl status systemd-bless-boot.service

# Boot chain (if SecureBoot enabled)
mokutil --sb-state
sudo bootctl status

# Latest version is what you expect
cat /usr/share/myosi/version
```

---

# Signing keys (appendix)


Two keypairs sign every myosi build:

| Key | Algorithm | Validity | Use |
|-----|-----------|----------|-----|
| `boot.key` / `boot.crt` | RSA-4096 SHA-384 | 5 years | sd-boot binary, UKIs, MOK enrollment |
| `image.key` / `image.crt` | RSA-4096 SHA-384 | 5 years | dm-verity root hashes, sysext signatures |

`image.key` is RSA-4096 because `systemd-repart` wraps the dm-verity root hash in PKCS#7/CMS, and OpenSSL 3.x refuses to sign PKCS#7 with EdDSA keys.

## Layout

```text
keys/
├── boot.key
├── boot.crt
├── image.key
├── image.crt
└── OVMF_VARS-enrolled.fd
```

All key material is gitignored. The same paths are used for local and CI builds; the source of the files determines the trust context.

- Local builds populate `keys/` with `./scripts/generate-keys.sh`.
- CI builds decode `MYOSI_*` GitHub Secrets into `keys/`.
- The image ships only the public certs at `/usr/share/myosi/keys/` for manual MOK enrollment. Each cert is shipped twice: `boot.crt` / `image.crt` in PEM form (for `openssl x509 -text` and human inspection) and `boot.der` / `image.der` in DER form (which is what `mokutil --import` actually requires — it rejects PEM). The base image carries `openssl` too if you need to roll your own conversion.

## Generating keys

```bash
./scripts/generate-keys.sh
```

What the script does (updated 2026-06-03):

1. Generates `boot.key`/`boot.crt` and `image.key`/`image.crt` (RSA-4096 SHA-384) if they don't exist. Reuses existing keys otherwise.
2. Locates a **4 MiB** OVMF varstore template (matches `OVMF_CODE_4M.secboot.qcow2` which modern qemu q35+smm consumes). On Fedora 44 the 4 MiB variant ships only as `.qcow2`, so the script converts via `qemu-img convert -O raw` to a usable `.fd`. Falls back to the 2 MiB variant last — a 2 MiB varstore paired with the 4 MiB firmware silently rejects all stored variables and OVMF falls back to "No bootable option."
3. Enrolls keys via the `virt.firmware` Python library directly (not the `virt-fw-vars` CLI):
   - PK / KEK / db ← `boot.crt`
   - db ← `image.crt` (so the kernel's `.platform` keyring contains it post-boot for verity validation)
   - MokList ← `boot.crt` (so shim trusts our locally-signed UKIs without manual mokutil enrollment)
   - KEK ← Microsoft KEK keys (`add_microsoft_kek_keys('all')`)
   - db ← Microsoft UEFI CA + Windows PCA (`add_microsoft_keys('all')`)
4. `enable_secureboot()` sets the SB-enabled flag.

The Microsoft keys are required because CI builds use `ShimBootloader=signed` — Fedora's MS-signed shim validates against Microsoft UEFI CA in db. Without them OVMF rejects the shim with `Access Denied`.

Requirements on the host:

```bash
sudo dnf install -y python3-virt-firmware qemu-img edk2-ovmf openssl
```

## Preparing CI secrets

Generate or choose the signing keypair, then base64-encode the four files for GitHub Actions secrets:

```bash
base64 -w0 boot.key   > MYOSI_BOOT_KEY.b64
base64 -w0 boot.crt   > MYOSI_BOOT_CRT.b64
base64 -w0 image.key  > MYOSI_IMAGE_KEY.b64
base64 -w0 image.crt  > MYOSI_IMAGE_CRT.b64
```

Store the private keys in an encrypted backup outside the repository.

## Rotation

At year 4.5 or after compromise:

1. Generate a new keypair.
2. Add it to GitHub Secrets under temporary names.
3. Build one transition release and enroll the new certs on each host with `mokutil --import /usr/share/myosi/keys/{boot,image}.der`.
4. Switch CI to the new secrets.
5. Retire the old secrets.

## Enrollment on a SecureBoot-disabled host

mokutil still works. Shim's MokManager UI runs at boot whenever an enrollment is queued, regardless of SecureBoot state. Sequence:

```bash
sudo mokutil --import /usr/share/myosi/keys/boot.der /usr/share/myosi/keys/image.der
# set a one-time MOK enrollment password when prompted
sudo reboot
# at the MokManager menu: Enroll MOK → Continue → Yes → enter the password → Reboot
sudo keyctl list %:.machine   # verify the certs are loaded
```

On Fedora 44 the `.machine` keyring is linked into the secondary keyring chain used by dm-verity, so `.machine`-enrolled `image.crt` satisfies sysext signature validation even with SB off. If your kernel does NOT wire `.machine` to verity (older or vanilla configurations), rebuild sysexts unsigned by switching `mkosi.shared/sysext.conf` from `Verity=signed` to `Verity=yes` — Merkle-tree integrity stays, the PKCS7 sig is dropped, no keyring lookup is needed.
