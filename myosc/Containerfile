# syntax=docker/dockerfile:1
#
# Builds the myosc image: a read-only, dm-verity protected Fedora-based OS.
# The steps live in scripts/, the configuration in config/; this file only wires them together.
#
#   toolbox      the tools every stage below builds with, and the package repositories
#   kernel-modules  out-of-tree kernel modules (NVIDIA, ...), built for the kernel the root installs
#   rootfs       installed packages, configuration overlay and the factory /etc
#   initrd       the systemd initrd, packed as a cpio archive
#   sealed-root  the root as a read-only erofs image with its dm-verity hash tree
#   image        signed boot chain, signed UKI and the disk image
#   artifacts    only the files worth keeping, for `podman build --output`
#
# Build it with ./build.sh. Scripts that need secrets read them from /run/secrets,
# where `RUN --mount=type=secret` puts them for that one step.

ARG FEDORA_RELEASE


FROM registry.fedoraproject.org/fedora:${FEDORA_RELEASE} AS toolbox
RUN --mount=type=cache,target=/var/cache/libdnf5,sharing=locked \
    dnf5 --assumeyes --setopt=install_weak_deps=False install \
        erofs-utils veritysetup cryptsetup util-linux \
        sbsigntools systemd-ukify python3-pefile systemd-udev \
        dosfstools mtools \
        openssl cpio zstd kmod gawk findutils glib2-devel efitools
COPY config/repos/ /etc/yum.repos.d/
COPY config/image.conf /config/image.conf
COPY scripts/lib/ /scripts/lib/


FROM toolbox AS feature-definitions
COPY config/features /config/features
RUN cd /config/features \
    && find . \( -name 'packages.*' -o -name kernel-module.sh \) -print0 \
        | cpio --null --pass-through --make-directories /definitions


FROM toolbox AS kernel-modules
ARG FEATURES
COPY scripts/build-kernel-modules.sh scripts/feature-files.sh /scripts/
COPY --from=feature-definitions /definitions /config/features
RUN --mount=type=cache,target=/var/cache/libdnf5,sharing=locked \
    /scripts/build-kernel-modules.sh /out $(/scripts/feature-files.sh kernel-module.sh ${FEATURES})


FROM toolbox AS rootfs
ARG VERSION=dev
ARG FEATURES
ENV VERSION=${VERSION} LOCAL_RPMS=/kernel-modules/rpms

COPY scripts/install-packages.sh scripts/feature-files.sh /scripts/
COPY --from=feature-definitions /definitions /config/features
COPY --from=kernel-modules /out/ /kernel-modules/
RUN --mount=type=cache,target=/var/cache/libdnf5,sharing=locked \
    /scripts/install-packages.sh /rootfs $(/scripts/feature-files.sh packages.txt ${FEATURES})

COPY scripts/verify-packages.sh /scripts/
RUN /scripts/verify-packages.sh /rootfs $(/scripts/feature-files.sh packages.verify ${FEATURES})

COPY scripts/sign-kernel-modules.sh /scripts/
RUN --mount=type=secret,id=boot.key --mount=type=secret,id=boot.crt \
    /scripts/sign-kernel-modules.sh /rootfs /kernel-modules

COPY scripts/apply-overlay.sh /scripts/
COPY config/features /config/features
RUN /scripts/apply-overlay.sh /rootfs $(/scripts/feature-files.sh rootfs ${FEATURES})
COPY config/partitions/*.conf /rootfs/usr/lib/repart.d/
RUN --mount=type=secret,id=data.key \
    install -D -m 0600 /run/secrets/data.key /rootfs/usr/share/myosc/keys/data.key

COPY scripts/sign-boot-loader.sh /scripts/
RUN --mount=type=secret,id=boot.key --mount=type=secret,id=boot.crt \
    /scripts/sign-boot-loader.sh /rootfs

COPY scripts/configure-rootfs.sh scripts/snapshot-factory-etc.sh /scripts/
RUN /scripts/configure-rootfs.sh /rootfs \
    && /scripts/snapshot-factory-etc.sh /rootfs


FROM toolbox AS initrd
ARG SOURCE_DATE_EPOCH=0
ARG BUILD_MODE=release
ENV SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH} BUILD_MODE=${BUILD_MODE}

COPY scripts/install-packages.sh /scripts/
COPY config/initrd/packages.txt /config/initrd-packages.txt
RUN --mount=type=cache,target=/var/cache/libdnf5,sharing=locked \
    /scripts/install-packages.sh /initrd-root /config/initrd-packages.txt

COPY scripts/assemble-initrd.sh /scripts/
COPY config/initrd/rootfs /config/initrd/rootfs
COPY config/partitions/*.conf /config/partitions/
RUN /scripts/assemble-initrd.sh /initrd-root /config/initrd/rootfs /config/partitions

COPY scripts/copy-initrd-modules.sh /scripts/
COPY config/initrd/modules.txt /config/initrd-modules.txt
RUN --mount=type=bind,from=rootfs,source=/rootfs,target=/kernel-root \
    /scripts/copy-initrd-modules.sh /initrd-root /kernel-root /config/initrd-modules.txt

COPY scripts/pack-initrd.sh /scripts/
RUN --mount=type=secret,id=data.key \
    install -m 0600 /run/secrets/data.key /initrd-root/usr/share/myosc/keys/data.key \
    && /scripts/pack-initrd.sh /initrd-root /out/initrd.cpio.zst


FROM toolbox AS sealed-root
ARG VERSION=dev
ARG SOURCE_DATE_EPOCH=0
ARG BUILD_MODE=release
ENV VERSION=${VERSION} SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH} BUILD_MODE=${BUILD_MODE}

COPY scripts/seal-root.sh scripts/sign-root-hash.sh /scripts/
RUN --mount=type=bind,from=rootfs,source=/rootfs,target=/rootfs \
    --mount=type=secret,id=boot.key --mount=type=secret,id=boot.crt \
    /scripts/seal-root.sh /rootfs /out \
    && /scripts/sign-root-hash.sh /out/root.hash /out/root.verity-sig


FROM toolbox AS image
ARG VERSION=dev
ARG SOURCE_DATE_EPOCH=0
ARG EXTRA_CMDLINE=
ARG FEATURES
ENV VERSION=${VERSION} SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH} EXTRA_CMDLINE=${EXTRA_CMDLINE}

COPY scripts/ /scripts/
COPY config/boot /config/boot
COPY config/features /config/features
COPY config/partitions /config/partitions
COPY --from=sealed-root /out /sealed-root
COPY --from=initrd /out/initrd.cpio.zst /initrd.cpio.zst

RUN --mount=type=bind,from=rootfs,source=/rootfs,target=/rootfs \
    --mount=type=secret,id=boot.key --mount=type=secret,id=boot.crt \
    /scripts/build-boot-chain.sh /rootfs /esp /config/boot/loader.conf

RUN --mount=type=bind,from=rootfs,source=/rootfs,target=/rootfs \
    /scripts/build-microcode.sh /rootfs /microcode.cpio

RUN --mount=type=bind,from=rootfs,source=/rootfs,target=/rootfs \
    --mount=type=secret,id=boot.key --mount=type=secret,id=boot.crt --mount=type=secret,id=pcr.key \
    /scripts/build-uki.sh /rootfs /initrd.cpio.zst /microcode.cpio /sealed-root/root.hash /sealed-root/root.p7s /esp \
        $(/scripts/feature-files.sh cmdline.txt ${FEATURES})

RUN /scripts/build-disk-image.sh /esp /sealed-root /config/partitions /out


FROM scratch AS artifacts
COPY --from=image /out /
COPY --from=image /esp/EFI/Linux /
COPY --from=image /esp/keys/boot.der /
COPY --from=sealed-root /out /
COPY --from=initrd /out/initrd.cpio.zst /
