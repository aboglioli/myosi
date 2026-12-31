# AGENTS.md — working on myosi

Rules for agents changing this repository. `README.md` is for people building,
installing and operating myosi; this file is for whoever edits it. Your own
global directives still apply; where this file is more specific, it wins inside
this tree.

## What this is

An atomic Linux distribution on Fedora 45, built with raw mkosi and systemd
primitives. Signed dm-verity erofs roots kept as image files on one images partition, signed sysexts for
optional features (kernel modules included), and an `/etc` assembled in the
initrd as an overlay: the verity-baked factory tree underneath, a btrfs
subvolume on the encrypted data pool holding only what a host changed. The same
base image runs on every host; features are enabled per host as sysexts.
Layout:

```
myosi/
├── mkosi.conf, mkosi.conf.d/   main image (base) config and package lists
├── mkosi.images/               sub-images: base-tree, initrd, desktop, devel,
│                               containers, virt, nvidia, nvidia-580xx, zfs
├── mkosi.shared/               shared build helpers: sysext-build.sh (sysext_install,
│                               sysext_finalize), kmod-build.sh, nvidia-build.sh,
│                               zfs-build.sh, postinst-common.sh
├── mkosi.extra/                files copied into the base: etc/ (snapshotted to
│                               /usr/share/factory/etc, the overlay lower), usr/
├── mkosi.profiles/             containers/desktop/virt: Packages= + mkosi.extra,
│                               shared by the baked --profile= build and the sysext
├── mkosi.sandbox/              build-time-only dnf config and third-party repo files
│                               (never deployed)
├── mkosi.repart/               build-time partition defs (4); the runtime set (3:
│                               esp, images, data) lives in
│                               mkosi.extra/usr/lib/repart.d/
├── mkosi.postinst, mkosi.finalize, mkosi.version
├── scripts/                    host-side build/CI helpers (keys, assemble-disk-image,
│                               sysupdate manifest, VM boot test)
├── scripts/check/              static checks run by `just check`
├── tests/                      one `*.test.sh` per behaviour; needs no build, no root
├── keys/                       signing key staging (key material is gitignored)
├── credentials/                examples only
├── .github/workflows/          build.yml (validate, build, release), vm-test.yml
└── justfile                    developer and operator commands
```

Read **Runtime layout and invariants** below before changing boot, `/etc`,
sysext, mount or unit behaviour.

## Workflow

- Base branch `main`. Work in a worktree under `.worktrees/`, flat, named after
  the branch with `/` replaced by `-` (`fix/foo-bar` → `.worktrees/fix-foo-bar`).
  Branches are `<type>/<slug>`; pick the type from the primary commit.
- Conventional commits, one line, scope = area (`desktop`, `nvidia`, `power`,
  `etc/containers`, `boot`, `update`, `sysext`). Mark breaking changes with `!`.
- Every commit is signed. Check the GPG cache first and never start a commit
  with it cold (the passphrase prompt breaks the agent's terminal); ask the
  owner to warm it. Never disable signing to get past it.
- **Public repository.** Never push, tag, release or open a PR unless asked in
  the session. Never add `Co-Authored-By`, "Generated with" or any AI
  attribution to commits or PR text. Signing keys, the LUKS bootstrap key and
  host-specific data never enter the repo.
- Do not write host names, addresses, hardware models, serial numbers or
  per-host incidents into this repository (code, comments, README, AGENTS.md,
  commit or PR text). Describe the mechanism in general terms.
- PR descriptions are short prose: what changed, why, what you checked and what
  you did not. Pass bodies from a file or a quoted heredoc so backticks are not
  escaped.
- Releases are calver tags `YYYY.MM.DD.NN` (`-rc.N` / `-beta.N` / `-alpha.N` for
  prereleases), no `v` prefix. A tag builds and uploads the signed artifacts to
  a GitHub Release; hosts pull them with `sysupdate`. Do not tag.
- Keep `README.md` user-facing: what it is, how to build, install and operate
  it, and the specifications users rely on. Design rationale, invariants,
  exceptions and gotchas go here. When you move a section, fix every
  reference to it, including comments in unit files and scripts.
- Never run mount or umount experiments against the live `/etc`, `/usr` or
  `/var`. Use `unshare -m` or a throwaway namespace/VM; a stray `umount /etc`
  takes a host down.
- Run `just check` before committing. It lints every script with shellcheck
  at `warning` level from a pinned image (needs podman), checks the recipes
  and the build scripts, and runs every `tests/*.test.sh`. CI runs the same.

## Validating a change

CI (`build.yml`) runs on PRs and only publishes on tags. Its `validate` job
runs `just check` (shellcheck over every script, actionlint over the workflows
with every action pinned to a commit, no recipe splicing a parameter into shell
text, no postinst running a raw `dnf` package operation, and the tests) and
parses `mkosi summary`. The full build, the release staging and the
first-boot qemu test (`vm-test.yml`) run on release builds.

```bash
just check            # lint + tests, no build and no root
just build            # incremental local image (mkosi -fi)
just build full       # clean build (mkosi -ff), what CI does
just vm               # boot the result in qemu
```

Say in the PR what you did not boot or build. Logic that needs a compositor, a
battery or a GPU can be tested against stubs (a fake `niri`, a fake sysfs); say
so.

## Operator commands and tests

`myosi <recipe>` imports every `*.just` under `/usr/share/myosi/just` into one
justfile with `set positional-arguments`.

- **A recipe never interpolates one of its parameters** (`{{name}}`) into its
  shell text: a value with a quote or a semicolon would run as a command, as
  root. Parameters reach the recipe as `"$1"` or `"$@"`.
  `scripts/check/check-recipes.sh` fails `just check` on a spliced parameter and
  when the shipped modules do not parse together.
- **A recipe that takes arguments or holds logic is a script in
  `/usr/libexec/myosi` with a test**; the recipe only calls it with `"$@"`.
  The script validates every argument before it acts and sources `lib.sh`
  relative to itself, so the test runs it from the repository.
- **Tests** are `tests/*.test.sh`, each ending with `<name>: ok`. They run the
  real script against temporary directories and replace only what needs root
  or hardware, through the script's documented environment variables or a stub
  earlier on `PATH`. No shared test helper files. Add or extend a test with
  every behaviour change. A test never cuts lines out of a script, and no
  script grows a switch that turns a production check off.
- What no test covers: anything that needs a boot, a real disk, a TPM or a
  release. Say in the PR that it was not exercised.

## Decisions and exceptions

These are deliberate. Do not "fix" them.

| Item | State | Why |
|---|---|---|
| `containers` and `virt` baked into the base via `Profiles=` while their sysexts are still built | accepted | Their sysext artifacts are kept for the planned sysext-only transition; they are redundant today |
| Signing keys, LUKS bootstrap key | public release carries the bootstrap key | A host is "finalized" only after the bootstrap keyslot is killed and `myosi security-check` passes. The keys that sign releases never enter the repo |
| `Wants=` in target drop-ins, never `Upholds=`, to enable a sysext unit | rule | See "Enabling units without presets" |
| Sysexts never run `preset-all` | rule | A package's `[Install] WantedBy=` is inert in a sysext; enable through a `multi-user.target.d` drop-in under `/usr` |
| All package operations in postinst go through `sysext_install` / `sysext_remove` | rule, CI-enforced | A raw `dnf5 --installroot=` ignores mkosi's metadata snapshot and `WithRecommends=` |
| Locally built RPMs under `$SYSEXT_BUILD_DIR_REL`, never `/tmp`, `/run`, `/var/tmp` | rule | mkosi's dnf sandbox mounts over those three |
| Kernel modules in sysexts signed with `boot.key` | rule | `module.sig_enforce=1` |
| `lockdown=integrity` on the cmdline | accepted | Blocks hibernation and runtime writes to some knobs (for example `pcie_aspm` policy); a laptop can suspend but not hibernate |
| No `pcie_aspm.policy` on the base cmdline | declined | It can only be set there, the UKI is shared by every host, and firmware may disable ASPM anyway; add it per build in `mkosi.local.conf` after measuring |
| Rootless containers use `pasta`, the podman default | on | `slirp4netns` is gone in podman 6 |
| NVIDIA containers use CDI, not the legacy OCI hook | on | The base image ships no hook; clients that cannot pass a CDI device need a host-local hook |
| `NVreg_DynamicPowerManagement=0x02` stays | on | With an explicit value the driver does not set `power/control=auto` itself; `80-nvidia-pm.rules` and `myosi-power-tune` do |
| `nvidia-persistenced` and `nvidia-powerd` are not enabled | declined on laptops | UVM persistence mode blocks runtime D3. Dynamic Boost writes `scaling_max_freq` and would fight `power-tune`. Revisit per host with measurements |
| Power policy: no TLP, auto-cpufreq or `powertop --auto-tune` | declined | `power-profiles-daemon` and `power-tune` already own it; a second tool fights them and `--auto-tune` can suspend USB input devices |
| Charge limit 80% in `power-tune` | accepted | Battery longevity; override `CHARGE_END_THRESHOLD` in `/etc/myosi/power.conf` |
| PCI runtime PM is `auto` on AC too | rule | `on` forbids runtime suspend and would hold a hybrid-graphics dGPU awake while docked |

## Work already done: things to keep in mind

Short lessons from recent work, so they are not rediscovered.

**Hybrid graphics (NVIDIA + Intel/AMD iGPU)**

- The compositor renders on the iGPU. niri still registers the NVIDIA DRM node
  as a secondary device and keeps it open, so `nvtop` lists it with a few MiB
  and 0% load; that is not rendering. The dGPU can still suspend, because with
  fine-grained runtime D3 an idle handle and a small VRAM footprint do not block
  it. Do not ignore the dGPU in niri's config: its connectors often carry the
  HDMI and some DisplayPort outputs.
- `prime-run` ships in the `nvidia` and `nvidia-580xx` sysexts for per-app
  offload. Vulkan games pick the discrete GPU themselves; OpenGL and EGL apps
  need `prime-run`.
- **Runtime D3 check** (do this on any hybrid laptop before releasing):
  `grep -E 'Runtime D3|Video Memory' /proc/driver/nvidia/gpus/*/power` must say
  `Enabled (fine-grained)` and `Video Memory: Off` once idle, and
  `/sys/bus/pci/devices/<bdf>/power/runtime_status` must read `suspended`. See
  the troubleshooting entry in `README.md`.
- On Linux 7.3 the open NVIDIA module's probe thread cannot read the PCI config
  file, so runtime D3 is silently disabled; fixed in driver 620.85.02. Nothing
  pins the driver version, so a release installs the newest stable `akmod-nvidia`
  when mkosi syncs its metadata. RPM Fusion promotes a build days after its
  files appear, and an RPM's mtime is its build date, not its promotion date.
  Check the version in the build log before tagging.
- Flatpak apps get NVIDIA GL from a runtime extension named after the driver
  version (`org.freedesktop.Platform.GL.nvidia-<version>`). After a driver bump
  the matching extension must be installed (`flatpak update`), or apps fall back
  to Mesa.
- A browser or monitoring widget that polls `nvidia-smi` or opens the NVIDIA
  nodes can keep the dGPU awake. Check `runtime_status` with the desktop
  running before blaming the driver.

**Laptop power**

- `myosi-power-tune` (base image) applies the AC/battery policy at boot, on AC
  changes (udev), and on resume. It waits for `power-profiles-daemon` and uses
  `DefaultDependencies=no` to avoid an ordering cycle with it. It is gated on
  `BAT*`, so servers and desktops skip it.
- The desktop sysext ships `myosi-display-refresh-rate.service`, a user unit
  wanted by `niri.service`. It lowers the built-in panel (`eDP-*`, `LVDS-*`,
  `DSI-*`, by connector name, never a hardcoded output) to its lowest usable
  refresh rate on battery and restores the saved mode on AC. Test it with a stub
  `niri` fed real `niri msg -j outputs` JSON; external monitors must be left
  alone.
- Backlight dominates laptop power. Idle management (dim, blank, suspend) is a
  deliberate non-goal on the always-on laptop; do not add `swayidle` by default.
- Suspend is `s2idle`; whether the platform reaches S0ix depends on the dGPU
  reaching D3 and on firmware. Measure drain in suspend before changing
  `mem_sleep`.
- CPU idle states, PCI runtime PM, NVMe power states and Wi-Fi power saving are
  already on. The firmware can disable ASPM entirely; check the kernel log for
  "does not support PCIe ASPM" before spending time on ASPM policy.

**Known hazards and past regressions**

- **The ESP is found by what booted, never by label.** Every myosi disk
  carries a partition labelled `esp`, so a static `efi.mount` on that label
  could mount the ESP of a disk the system did not boot from; `sysupdate` then
  wrote the new UKI there, reported success and the machine kept booting the
  old one. The `myosi-esp-mount` generator now writes `efi.mount` from
  `LoaderDevicePartUUID`, the PARTUUID the boot loader reports for the
  partition it was loaded from, and writes nothing without that report.
  `esp-check` is the gate for every writer: `/efi` must be that partition, the
  PARTUUID must be unique among attached disks (a clone carries the same
  ones), and it must sit on the disk of the running root: the root device
  leads to a loop device, and the file behind that loop device must be on the
  mounted images partition (compared by device number, not by path). Call it before anything that writes to
  `/efi`. Do not add `efi.mount` back to a preset or reintroduce a label
  lookup for the ESP.
- **Mount experiments** run under `unshare -m` with a guard that refuses to
  proceed when `/proc/self/ns/mnt` equals `/proc/1/ns/mnt`, against a loopback
  filesystem and a fake sysroot, never real paths. A stray `umount /etc` leaves
  no way to log in (NSS and PAM need `/etc`).
- **Rootless podman, a user mapping and CDI.** podman 6.2.0 added idmapped
  mounts to every CDI mount of a container with a user mapping (`keep-id`,
  `--uidmap`), which rootless cannot create, so such containers fail with
  `mount_setattr ... Operation not permitted`. Not NVIDIA-specific. Fixed in
  6.2.1. A rebuild only picks a Fedora update once it is stable.
- **GPU containers.** Use CDI. podman's Docker-compatible API silently ignores
  a `--gpus`-style device request; only a request with driver `cdi` works. The
  legacy OCI hook was removed from the base, and a stale copy left in a host's
  `/etc` upper keeps running until removed (it is inert only because the CDI
  spec sets `NVIDIA_VISIBLE_DEVICES=void`).
- **kmscon VT shortcuts.** kmscon 10.1.2 added Alt/Logo+Left/Right VT switching
  that fires even while a compositor started from a kmscon login runs. That is
  why the desktop logs in through greetd on tty1 instead of starting niri from a
  kmscon shell. Do not go back to launching the compositor from kmscon.
- **Host bridge.** One `br0` per host enslaving the NIC, shared by libvirt,
  podman and Incus (`myosi bridge-create`, in the base). The change runs
  under a NetworkManager checkpoint (`CheckpointCreate` with a rollback
  timeout, destroyed only once the addresses and default routes are back),
  so a lost SSH session cannot strand a headless host; keep any new network
  change inside one. Profiles are tracked by UUID in
  `/var/lib/myosi/bridge-<name>.uplink`, never by name. Routed/NAT subnets lose
  mDNS discovery and add latency for streaming workloads. macvlan cannot sit on
  a bridge slave (`Device or resource busy`) and keeps host-to-guest isolation,
  so it stays an option only for hosts without a bridge.
- **Where software goes:** system packages in the image (rebuild, never `dnf
  install` on a live host); shell/CLI tools Homebrew; toolchains mise; GUI apps
  Flatpak; services Podman quadlets; VMs and system containers libvirt/Incus.

**Desktop sysext**

- Login is greetd with tuigreet on tty1, which starts niri itself; kmscon owns
  the other VTs. greetd must be allowed to take tty1 as its own terminal (the
  unit must not set `StandardInput=tty`, which makes tty1 its controlling
  terminal and fails). kmscon holds DRM master on every GPU while its tty is
  shown, so a compositor started from a kmscon login needs the wrapper.
- Flatpak app scopes get a short `TimeoutStopSec` because Chromium/Electron apps
  under zypak deadlock when their scope is stopped; do not replace it with a
  custom stop script.
- PAM services shipped by a sysext live in `/usr/lib/pam.d`; `/etc/pam.d` from a
  package is stripped and PAM falls back to `pam_deny`.
- The desktop sysext replaces Fedora's `ffmpeg-free` with RPM Fusion's `ffmpeg`.
  Because sysext layers shadow files by name order, any sysext that pulls a
  `-free` libav copy hides the full one; `swap_buildroot_ffmpeg_free` fails the
  build when that happens.

**Build and release**

- A release is public only after `scripts/publish-release.sh` has compared the
  checksum GitHub reports for every uploaded asset with the staged
  `SHA256SUMS`. It creates a missing release as a draft, and a draft is never
  Latest, so hosts never see a half-uploaded release. Do not go back to
  `gh release create <tag> <files>` or to publishing before the comparison.
- The build job refuses a tag whose commit is not on `main`.
- `mkosi.shared/finalize-common.sh` deletes what the account tools and
  scriptlets leave in `/etc` during the build (`passwd-`, `shadow-`, `group-`,
  `gshadow-`, `.pwd.lock`, a `brlapi.key` generated once and therefore shared
  by every host), and `verify-factory-etc.sh` then fails the build on any of
  them, on a private key or SSH host key, and on a set machine-id. When it
  fails on a new file, remove the file in the build; do not loosen the check.
- The update manifest is not GPG-signed (`Verify=false` in the transfers).
  Turning it on takes two releases: one that ships the public keyring in the
  image and signs `SHA256SUMS.gpg`, and a later one that sets `Verify=true`,
  once every host runs an image that has the keyring. Flipping both at once
  cuts every host off from updates.

- Build helpers fail loudly: prefer an assertion that a swap or install really
  happened over trusting `skip_if_unavailable`.
- A kernel-module sysext must be built against the same kernel and metadata
  snapshot as `base-tree`, which is why `sysext_install` exists.
- When a version-dependent behaviour matters (driver, kernel), verify it from
  the build log and the running host, not from file timestamps or package
  names.


## Runtime layout and invariants

The load-bearing paths, ordering rules and known footguns. `README.md` has the
"Where things live" table; the rest is here. The canonical implementation lives
in the source files referenced.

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

This is what makes sysext updates follow the root image: sysupdate stages the
new generation's raws next to the current ones, the reboot into the new
root image selects the new sysexts, and a rollback (sd-boot menu or
boot-counting) into the old image re-selects the old sysexts — kernel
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
`--enable-decoder=` allowlist that omits `h264` and `hevc`. An
image-side decision undoes that:

- **desktop** swaps `ffmpeg-free` for RPM Fusion's `ffmpeg` in its
  `mkosi.postinst` — `--allowerasing`, because both Provide `ffmpeg`
  and `Packages=` has no per-package erase.

This matters far beyond the `ffmpeg` CLI: anything linking the system
`libavcodec.so.62` / `libavformat.so.62` / `libavutil.so.60` gets exactly the
codecs the merged `/usr` resolves to.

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

**Three units.** Assembling `/etc` is declarative:

| Unit | Does |
|---|---|
| `sysroot-.etc.mount` | mounts `subvol=/etc` at `/sysroot/.etc` |
| `myosi-etc-prepare.service` | `mkdir` the two layer dirs, apply the queued resets, stamp `etc_t` on both |
| `sysroot-etc.mount` | mounts the overlay onto `/sysroot/etc` |

The middle one is a list of `ExecStart=` lines; its only script is
`apply-etc-reset` (below). Its labelling step is not optional: overlayfs takes the merged `/etc`'s own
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
- **The upper of a mounted overlay is never edited.** The kernel makes no
  promise about the view until the overlay is re-established, removing a
  directory there empties its merged listing, and only the initrd can
  re-establish `/etc`. `myosi etc-reset` and `etc-prune apply` therefore
  only append paths to `/.etc/reset.queue`; `apply-etc-reset` in the initrd
  removes them between the subvolume mount and the overlay mount. It skips
  a path with `..` or with a symlink among its parents, keeps a path it
  could not remove in the queue, and always exits 0: a failed reset must
  not cost the boot. Do not add an `rm` in the upper to a command that runs
  on the booted system.
- `confext` is still dormant, and now overlaps more directly: a confext
  layer would stack its own overlay over this one and shadow operator
  writes. Reconciling the two still needs a design pass.

**Unlocking, and what a failure looks like.**

- `dev-mapper-data.device` carries `JobTimeoutSec=infinity` in the initrd.
  `sysroot-.etc.mount` waits for that device, and a device job gives up
  after 90 seconds by default — while `myosi-data-attach` may still be
  waiting for a passphrase typed at the console. Without the drop-in a slow
  typist gets a failed boot.
- `data-attach` tests the bootstrap key with `--disable-external-tokens`.
  With token plugins cryptsetup can open a sealed volume through its TPM2
  token and report success for a key file that opens nothing; the attach
  with that key file then fails over to a passphrase prompt on a host that
  should unlock unattended.
- Every unit of the chain lists `myosi-boot-failed.service` before
  `emergency.target` in `OnFailure=`. It only prints what to do next: the
  emergency shell is useless to someone without the root password.
- The chain still uses `Wants=`, as recorded in `myosi-data-attach.service`.
  Chaining the four units with `Requires=` and making
  `initrd-switch-root.target` require `sysroot-etc.mount` would state the
  intent better, but whether that stops the pivot after a failure, and
  whether it cascades a stop across the isolate, is only answered by
  breaking the unlock in a VM. Do that before changing it.

### Root images on the images partition

There are no root partitions. A host has `esp`, `images` and `data-luks`,
and every installed root is one file on `images`:
`myosi_<version>_<arch>.root.raw`.

**The file is a disk image, not a bare file system.** Inside it, behind a
partition table of its own, sit the erofs root, the dm-verity hash tree and
the PKCS#7 signature of the root hash: the bytes mkosi built, with the
PARTUUIDs mkosi gave them (the first and the last 128 bits of the root
hash). Attached with `losetup --partscan`, they show up as
`/dev/loopNp1..p3` with exactly the PARTUUIDs a root on real partitions
would have, so `systemd-veritysetup-generator` sets up the root from
`roothash=` as it always did. The kernel command line, the UKI and the
mkosi configuration did not change, and no hash offset has to be carried
anywhere. A flat erofs with the hash tree appended would need a private
offset on the command line and a private verity unit; do not go there
without a reason this format cannot serve.

**`root-attach` chooses by content, never by name.** The image is the file
whose partition table holds the PARTUUID that `roothash=` stands for. A file
name is something sysupdate needs, not something the boot trusts. The images
partition is the one with the private type UUID on the disk of
`LoaderDevicePartUUID`; without that report it must be the only one
attached, and between two it refuses rather than guesses. What the loop
device serves is then checked by dm-verity against the signed root hash, so
a wrong or altered file cannot boot; it can only fail.

**`/run/myosi/boot-disk`** is the disk that was booted, left by
`root-attach`. `systemd-repart` (both the initrd and the root unit) and
`data-attach` take the disk from it, because the device under `/` is now a
loop device and no longer leads to the disk through sysfs holders.
`resolve_boot_disk` in `lib.sh` and `esp-check` follow the loop device to
the device its backing file is on.

**The mount.** `/run/myosi/images`, ext4, `rw,noatime,nodev,nosuid,noexec`,
mounted in the initrd and inherited across the pivot like `/.etc`: no unit
in the real system owns it, so nothing tries to unmount the file system the
root is read from. `root-attach` runs `e2fsck -p` first and stamps
`var_lib_t` on the directory and the images, for the reason `etc-prepare`
labels the `/etc` layers: nothing is labelled when the partition is made and
the policy is not loaded yet. It is ext4 because it is in the kernel image,
`mkfs.ext4 -d` fills it at build time without root, and it grows while
mounted. It is not on `data-luks`: the root must be readable before the
data volume is unlocked, and its content is public anyway.

**Size.** `10-images.conf`: `SizeMinBytes=5G`, `SizeMaxBytes=20G`,
`Weight=200` against the data volume's 1000. The share reaches the 20G cap
at a disk of about 110G. First boot grows the partition while it is mounted
and `systemd-growfs` follows as `ExecStartPost=` of repart in the initrd;
that step is allowed to fail, since it costs space and not the boot.

**Updates.** `10-root.transfer` is `url-file` to `regular-file` with
`InstancesMax=2` and `ProtectVersion=%A`. Raising the number kept means
raising it in `90-uki.transfer` and the sysext transfers too, and checking
that the ESP and `images` hold that many. The root image is released
uncompressed, as the sysexts are; a release asset is limited to 2 GiB.

**The build.** `scripts/assemble-disk-image.sh` runs after mkosi. It copies
partitions and never rebuilds them, drops only the zero-filled tail of the
hash partition (mkosi sizes it at 400M for a tree of about 10M), refuses a
root whose PARTUUIDs are not the ones the UKI's root hash stands for, and
sets the owner of the image inside the file system to root, because
`mkfs.ext4 -d` records whoever ran it.

### Boot path summary

```
firmware → shim → systemd-boot → UKI (signed; kernel + initrd + cmdline + os-release)
   initrd: myosi-root-attach → find the images partition on the disk the boot
                              loader was loaded from, mount it at /run/myosi/images,
                              attach the root image whose root PARTUUID matches
                              roothash= as a read-only loop device with partitions,
                              leave /run/myosi/boot-disk
           systemd-veritysetup → map /dev/loopNp1 + p2 from roothash=, mount root RO
           systemd-repart /run/myosi/boot-disk → first boot: grow images, create
                              data-luks with /var and /etc subvolumes; then growfs images
           myosi-data-attach → find Type=var on /run/myosi/boot-disk, unlock as /dev/mapper/data
                              + unlock any data-N pool members from any disk
                              + btrfs device scan to register all pool members
           sysroot-.etc.mount    → /sysroot/.etc (btrfs subvol=/etc)
           myosi-etc-prepare     → mkdir /.etc/{etc,.work}, apply queued
                                   /etc resets, stamp etc_t
           sysroot-etc.mount     → overlay onto /sysroot/etc
                                   lower=/usr/share/factory/etc
                                   upper=/.etc/etc  work=/.etc/.work
           → switch_root
   real root: var.mount + home.mount + srv.mount (explicit units, all
                BindsTo=dev-mapper-data.device, Before=local-fs.target)
              systemd-sysext → merge /usr extensions
```

### A boot is blessed only after the health check

`systemd-bless-boot` marks the booted UKI good once `boot-complete.target` is
reached. `boot-complete.target.d/10-myosi.conf` makes that target require
`myosi-health.service`, so an image that boots but does not work stays on
trial and sd-boot returns to the previous one when its tries run out.

- `health-check` has the base checks built in (sealed verified root, state on
  the data pool from the right subvolumes, `/etc` overlay, `esp-check`,
  SELinux enforcing) and then runs every executable in
  `/usr/lib/myosi/health.d` and `/etc/myosi/health.d`.
- **A false failure costs a release**: three boots later every host is back on
  the old image. A base check must hold on every supported host, a check
  shipped by a sysext on every host that enables it, and none may depend on
  the network. A check that cannot be carried out fails; do not turn "could
  not find out" into a pass.
- The first check added to the image's `health.d` needs a boot test before a
  release; the first-boot qemu test asserts `health-check` passes.
- `health-failed` restarts only a host that opted in
  (`/etc/myosi/reboot-when-unhealthy`) and only while `LoaderBootCountPath`
  exists, so a blessed image is never restarted by it.
- `systemd-sysupdate.timer`, when an operator enables it, calls sysupdate
  directly and bypasses `myosi update`: no `esp-check`, no vacuum, no unpin.
  The health check on the next boot still runs `esp-check`.
- `rollback` chooses by version among `/efi/EFI/Linux/<IMAGE_ID>_*.efi` and
  skips entries with no tries left and entries newer than the running image.
  `update` releases a pinned default only when the set of boot images changed.

### Locking root

`myosi root-lock` is the only documented way to lock root. `user-guard
can-lock-root` allows it when the account behind `SUDO_USER` is a member of
`wheel` that could log in afterwards: a usable password and shell, not locked
or expired, and for a homed account a home that is present. Wheel membership
is read from both NSS and `userdbctl`, because a homed record's groups can be
missing from the plain group lookup. Any lookup that fails refuses the lock;
an empty answer is never taken for "no administrators, go ahead".

### Sealing the data volume

`data-seal` replaces the public bootstrap key with a TPM2 slot (or a
passphrase) and a recovery key. The invariants its test pins:

- The device comes from `data-device`: the LUKS2 device behind the mapping
  `/var` is mounted from. Never `by-partlabel/data-luks`, which a second
  myosi disk also carries.
- `bootstrap-key-state` answers `slot N` or `retired`, and `retired` only on
  cryptsetup's "no key available" status (2). Any other failure is an error:
  an unreadable device must never read as sealed. It runs with
  `--disable-external-tokens`, or a TPM2 token would answer for the key file.
- A bootstrap slot is removed only after the new unlock method and the
  recovery key were each proven to open the volume through their own slot,
  and never when it is one of those two slots.
- Secrets are read with `IFS= read -r -s`: without `IFS=` the shell trims the
  passphrase and another one than the owner typed is enrolled.
- The TPM2 policy is PCR 7+14 because the UKI carries no signed PCR policy
  (`SignExpectedPcr=no`). With one, `--tpm2-public-key-pcrs=11` would survive
  firmware updates; that is a separate decision.
- `security-check` and `update` ask `data-seal --check`; they do not test the
  key themselves.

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
- **`fs.file-max` is not shipped.** systemd sets it to the kernel's maximum
  at boot; a line here only lowers it.
- **No `net.core.{r,w}mem_default`.** A raised default is charged to every
  socket; only the `*_max` ceilings and the TCP triplets are raised.
- `61-writeback-limits.rules` caps the dirty data of removable, rotational
  and MMC disks (`bdi/strict_limit` + `bdi/max_bytes`), so a copy to a slow
  disk cannot "finish" at once and then stall `sync`, unmount and suspend.
  Its USB rule is last on purpose: later assignments win.
- `myosi-btrfs-reclaim.conf` turns on dynamic and periodic reclaim of data
  chunks through `/sys/fs/btrfs/*/allocation/data/`. It is a tmpfiles `w`
  line, applied after the pool is mounted.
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
   see [Post-installation](README.md#3a-post-installation--create-your-user-then-lock-root). Until then, sysext group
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

Seen once; the culprit was never identified. Ruled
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
| `/run/myosi/images/myosi_<VER>_<ARCH>.root.raw` | Root images on the images partition. `InstancesMax=2`: the running one and the previous or staged one. |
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

Both were seen together in one boot:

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
  [Choosing a user storage mode](README.md#choosing-a-user-storage-mode). Decoupled from `systemd-homed.service`
  ExecStartPost (Type=notify on homed used to mask provisioning
  failures because READY=1 fires before ExecStartPost runs). **No
  instance is enabled by default** — the image ships no interactive user
  (see [Post-installation](README.md#3a-post-installation--create-your-user-then-lock-root)). `myosi user-create` writes
  the record and enables the unit, or a rebuilt image pre-bakes one by
  shipping `/usr/share/myosi/users/<name>.user` via `mkosi.local.conf`
  `ExtraTrees=` — the sweep picks it up with no symlink needed.
- `nvidia-cdi-refresh.service` ships `10-myosi-no-rate-limit.conf`
  (`StartLimitIntervalSec=10s` + `StartLimitBurst=20`) — its path watcher
  fires twice per `sysext-modules-refresh` run, so the default 5-in-10s
  limit produced spurious failures. The window stays bounded on purpose:
  the old `StartLimitIntervalSec=0` hid a 27k-restart `Upholds=` loop.
  See [Enabling units without presets](#enabling-units-without-presets-wants-not-upholds).
- `systemd-repart.service` carries `10-myosi.conf`, in the initrd and in the
  root, naming the disk: `/run/myosi/boot-disk`. Left to itself repart works
  on the device under the root file system, which is the loop device of the
  root image; it then fails with "can't fit" against a device the size of one
  image. With the disk named, a settled host reports "No changes" and exits
  0, so exit code 1 is no longer accepted as success.

### Postinst package operations go through `sysext_install`

A `mkosi.postinst` that ran `dnf5 --installroot=` by hand inherited none of
mkosi's settings, and every gap turned into a release problem:

- **Metadata.** mkosi syncs repository metadata **once** per build and every
  image's own dnf pass reuses that snapshot. A raw `dnf5` fetched its own from
  whichever mirror the metalink returned, and Fedora's `updates` keeps only the
  newest kernel. A release failed this way: base-tree resolved
  a kernel published hours earlier, then `nvidia-580xx` landed on a mirror
  that did not have it yet (`No match for argument: kernel-devel-<version>`). Any package that must match the base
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
a path there is empty to dnf. Building the nvidia kmod in
`/tmp/nvidia-build` failed with `Failed to access RPM`.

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
  which is how hosts ended up without `/etc/myosi/users/`.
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
  [the sizing policy](README.md#3a1-user-management-with-systemd-homed).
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
A plain subvolume has to be seeded once and is then frozen: files added to `/usr/share/factory/etc` in later images never arrive, changed defaults never apply, and reconciliation depends on an operator remembering to diff after every upgrade. That is not a hypothetical — such a host ends up without `/etc/myosi/users/` and with a stale `selinux/targeted/contexts/`, because both changed in the factory tree after first boot and nothing carries such changes across. The overlay inverts the default: untouched paths track the image, touched paths stay yours, and the upper is an exact record of the difference.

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

## Design notes

### Image shape: minimal + first-boot expansion

The shipped `.raw.zst` is the **minimal partition layout**: the ESP and an
`images` partition just large enough for one root image. On first boot,
`systemd-repart` in the initrd reads `/usr/lib/repart.d/` (three
definitions: esp, images, data) and grows `images` to its share of the disk
and creates `data-luks` in the rest.

The exact same `.raw` works as USB live boot AND as installed root —
Lennart Poettering's "Fitting Everything Together" image-based OS
pattern. There is no installer-vs-runtime image split, no
`--profile=` flag, and no two-dir minimal/full confusion.

Layout sources:

| Dir | Consumer | Contains |
|-----|----------|----------|
| `myosi/mkosi.repart/` | mkosi auto-discovery at build time | 4 partition defs (ESP + root + verity + verity-sig). mkosi needs them to build and sign the root; they never reach a host as partitions of its disk |
| `scripts/assemble-disk-image.sh` | `just build` and CI, after mkosi | moves the three root partitions into the root image file and rewrites the disk as ESP + `images` |
| `myosi/mkosi.extra/usr/lib/repart.d/` | shipped in the main image and copied into the initrd sub-image via `ExtraTrees=` | 3 partition defs (esp, images, data-luks) |

`00-esp.conf` and `10-images.conf` must keep the `Type=` and `Label=` the
assembly script writes, so first-boot `systemd-repart` matches the existing
partitions instead of adding new ones. The private type UUID of the images
partition is written in three places: `10-images.conf`, `root-attach` and
`assemble-disk-image.sh`.

### systemd-credentials first-boot configuration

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

### Portable services support; no confext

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
| **v1.8: locked root + bootstrap via user sudo** | ⬅️ superseded — this shipped `root:!locked` plus a default `user`/`changeme`. Reversed once the repo went public: a generic `user` is unrenameable (no `homectl rename`), so the image now ships **no** interactive user and a **console-only** root bootstrap instead. See [Post-installation](README.md#3a-post-installation--create-your-user-then-lock-root). |
| **v1.9: incremental build mode** | ✅ done — `just build` runs `mkosi -fi` for fast local iteration; `just build full` runs `mkosi -ff` for clean releases; CI workflow pinned to full. |
| **v2: real-hardware install** | ⬜ pending — dd → USB → install → boot a sacrificial target |
| **v3: sysupdate end-to-end** | ✅ done — `systemd-sysupdate` fetches straight from the public GitHub release (`url-file` + `SHA256SUMS`); base + enabled sysexts update as one atomic generation, machines as a separate component. |
| **v4: TPM2 enrollment + dual SecureBoot validation** | ⬜ pending |
| **v5: fleet rollout** | ⬜ pending — replace `myos` on remaining hosts |
| **v6: public artifact store decision** | ✅ resolved — the repo is public; GitHub Releases IS the artifact store, consumed natively by sysupdate (`releases/latest/download/` + manifest). The `gh`-backed cache fetcher is retired. |
