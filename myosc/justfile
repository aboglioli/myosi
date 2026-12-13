# Developer workflow for myosc. Run `just` to list the recipes.

mode := "dev"

default:
    @just --list

# Build the image in a mode: dev (fast) or release (best compression).
build mode=mode:
    BUILD_MODE={{mode}} ./build.sh image

# Build only up to a stage into a local image: rootfs, kernel-modules, initrd or sealed-root.
stage name:
    BUILD_MODE={{mode}} ./build.sh {{name}}

# Create the signing and bootstrap keys if missing.
keys:
    ./build.sh keys

# Boot the newest image in qemu; "fresh" starts from a new copy of the disk.
vm *args:
    ./vm.sh {{args}}

# Show how first boot partitions a disk of the given size.
plan size:
    ./plan-partitions.sh {{size}}

# Turn the build output into the files an update downloads.
release version:
    scripts/stage-release.sh out out/release {{version}}

# Lint the scripts, validate the features and run the tests; needs no build.
check: lint features test

lint:
    shellcheck -S style *.sh scripts/*.sh scripts/lib/*.sh tests/*.sh config/features/*/rootfs/usr/libexec/*/* config/features/*/rootfs/usr/bin/*

features:
    scripts/check-features.sh

test:
    @for test in tests/*.test.sh; do "$test"; done

# Remove the build output and the local stage images.
clean:
    rm -rf out
    -podman rmi -f $(podman images --filter reference='localhost/myosc-*' -q)
