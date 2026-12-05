#!/usr/bin/env bash
#
# Build Ubuntu Touch boot images for Xiaomi Redmi 6 Pro (sakura).
#
# Thin wrapper around the official UBports tooling:
#   https://gitlab.com/ubports/porting/community-ports/halium-generic-adaptation-build-tools
#
# It does four things the upstream script does not do on its own:
#   1. clones the build tools into ./build (git-ignored)
#   2. runs a clone-only pass, then merges device/halium.config into the kernel defconfig
#   3. runs the upstream build against ./workdir, producing ./out/device_sakura.tar.xz
#      plus workdir/tmp/partitions/boot.img
#   4. optionally retries the whole build with GCC 4.9 instead of clang
#
# Output:
#   out/device_sakura.tar.xz        device tarball (overlaystore + modules)
#   out/boot.img                    Halium boot image (kernel + initramfs)
#   workdir/tmp/partitions/boot.img the same image, where the build tools leave it
#
# Usage:
#   ./build.sh                 full build (clang, as deviceinfo says)
#   ./build.sh -c              clone only (kernel sources + prebuilts)
#   ./build.sh -k              rebuild the kernel/boot image only
#   KERNEL_GCC=1 ./build.sh    same build, but with the GCC 4.9 prebuilts instead of clang
#   BUILD_DIR=/tmp/wd ./build.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

BUILD_TOOLS_DIR="${BUILD_TOOLS_DIR:-$ROOT/build}"
BUILD_TOOLS_REPO="${BUILD_TOOLS_REPO:-https://gitlab.com/ubports/porting/community-ports/halium-generic-adaptation-build-tools.git}"
BUILD_TOOLS_BRANCH="${BUILD_TOOLS_BRANCH:-main}"
BUILD_DIR="${BUILD_DIR:-$ROOT/workdir}"
KERNEL_GCC="${KERNEL_GCC:-0}"

# shellcheck source=/dev/null
. "$ROOT/deviceinfo"
KERNEL_DIR_NAME="$(basename "${deviceinfo_kernel_source}")"
KERNEL_DIR_NAME="${KERNEL_DIR_NAME%.git}"
KERNEL_OBJ_DIR="$BUILD_DIR/downloads/KERNEL_OBJ"
KERNEL_IMAGE="$KERNEL_OBJ_DIR/arch/arm64/boot/${deviceinfo_kernel_image_name}"

if [ ! -f "$BUILD_TOOLS_DIR/build.sh" ]; then
    echo "==> Cloning halium-generic-adaptation-build-tools ($BUILD_TOOLS_BRANCH)"
    rm -rf "$BUILD_TOOLS_DIR"
    git clone --depth 1 -b "$BUILD_TOOLS_BRANCH" "$BUILD_TOOLS_REPO" "$BUILD_TOOLS_DIR"
fi

# The tools run `make <defconfig>` and then compile what that produced. Editing the
# defconfig file alone did not reach the compiler on this toolchain - v0.1.0 to v0.1.2
# shipped a stock LineageOS kernel that way (docs/PORTING_LOG.md, v0.1.3) - so the call to
# scripts/merge-kernel-config.sh is inserted directly after the defconfig step, where the
# fragment is folded into the generated .config that the compile actually reads.
# Idempotent: the marker keeps a second run from inserting it twice.
patch_build_tools() {
    # The tools repository keeps build-kernel.sh at its root; older layouts had it in a
    # build/ subdirectory. A wrong path here used to skip the patch silently, so a missing
    # file is an error now.
    local f=""
    for candidate in "$BUILD_TOOLS_DIR/build-kernel.sh" "$BUILD_TOOLS_DIR/build/build-kernel.sh"; do
        if [ -f "$candidate" ]; then
            f="$candidate"
            break
        fi
    done
    if [ -z "$f" ]; then
        echo "build.sh: cannot find build-kernel.sh in $BUILD_TOOLS_DIR" >&2
        exit 1
    fi
    if grep -q "sakura-merge-kernel-config" "$f"; then
        echo "==> $f already carries the Halium config merge"
        return 0
    fi
    python3 - "$f" <<'PY'
import sys

path = sys.argv[1]
with open(path) as fh:
    src = fh.read()
needle = 'make O="$OUT" $MAKEOPTS $deviceinfo_kernel_defconfig'
if needle not in src:
    sys.exit("build.sh: cannot find the defconfig step in " + path)
line = (
    '\n# sakura-merge-kernel-config: fold device/halium.config into the generated .config\n'
    '"${SAKURA_ROOT:?}"/scripts/merge-kernel-config.sh "$KERNEL_DIR" "$OUT" "$MAKEOPTS" || exit 1'
)
with open(path, "w") as fh:
    fh.write(src.replace(needle, needle + line, 1))
PY
    grep -q "sakura-merge-kernel-config" "$f" || {
        echo "build.sh: patching $f did not insert the config merge" >&2
        exit 1
    }
    echo "==> Patched $f to merge the Halium config fragment after the defconfig step"
}

patch_build_tools

# merge-kernel-config.sh is called from inside the tools' build, by absolute path.
export SAKURA_ROOT="$ROOT"

# Optional GCC fallback: the upstream scripts source ./deviceinfo themselves, so the only
# way to switch the toolchain from outside is to patch that file for the duration of the
# build. It is restored on exit, including on failure.
if [ "$KERNEL_GCC" = "1" ]; then
    echo "==> KERNEL_GCC=1: building with the GCC 4.9 prebuilts instead of clang"
    cp -f "$ROOT/deviceinfo" "$ROOT/.deviceinfo.orig"
    trap 'mv -f "$ROOT/.deviceinfo.orig" "$ROOT/deviceinfo" 2>/dev/null || true' EXIT
    sed -i 's/^deviceinfo_kernel_clang_compile=.*/deviceinfo_kernel_clang_compile="false"/' "$ROOT/deviceinfo"
    grep -q '^deviceinfo_kernel_clang_compile="false"' "$ROOT/deviceinfo" \
        || { echo "build.sh: could not switch deviceinfo to GCC" >&2; exit 1; }
    # Objects and .config from the failed toolchain must not be reused.
    rm -rf "$BUILD_DIR/downloads/KERNEL_OBJ" "$BUILD_DIR/tmp"
fi

# 1. clone-only pass: downloads prebuilts and the kernel source, builds nothing.
echo "==> Preparing kernel sources (clone-only pass)"
"$BUILD_TOOLS_DIR/build.sh" -b "$BUILD_DIR" -c "$@"

# 2. merge the Halium kernel config fragment into the device defconfig.
"$ROOT/scripts/prepare-kernel-config.sh" "$BUILD_DIR"

# 2b. instantiate the pstore region the vendor DTS reserves, so a boot that dies before
#     userspace still leaves a kernel log behind (docs/BOOT_LOG_COLLECTION.md).
"$ROOT/scripts/patch-kernel-dts.sh" "$BUILD_DIR"

# 2c. the initramfs overlay that copies pstore records to /data on the next boot. The build
#     tools' make-bootimage.sh merges ./ramdisk-overlay (it runs with the port root as cwd)
#     into the boot ramdisk, so the directory has to exist here, not in the tools checkout.
if [ ! -d "$ROOT/ramdisk-overlay/scripts/local-bottom" ]; then
    echo "build.sh: $ROOT/ramdisk-overlay/scripts/local-bottom is missing" >&2
    echo "build.sh: without it the pstore log capture hook is not in the boot ramdisk" >&2
    exit 1
fi
chmod 0755 "$ROOT/ramdisk-overlay/scripts/local-bottom/sakura-pstore"
echo "==> Initramfs overlay present (pstore log capture)"

# 3. Build the kernel from scratch, every time. CI caches workdir/downloads between runs,
#    so a KERNEL_OBJ with pre-built objects and a stale .config/auto.conf survives; make
#    then finds nothing to do and the old objects - compiled with the stock LineageOS
#    config - are linked into the new boot image. That is how v0.1.0 - v0.1.2 shipped a
#    kernel without devtmpfs (docs/PORTING_LOG.md, v0.1.3), and it survived a correct
#    .config because the object directory was newer than the config. A full kernel build
#    costs a few minutes and removes the whole class of problem.
if [ -d "$KERNEL_OBJ_DIR" ]; then
    echo "==> Removing $KERNEL_OBJ_DIR so the kernel is compiled with this run's config"
    rm -rf "$KERNEL_OBJ_DIR"
fi

# 4. Refuse to reuse objects from a different compiler. The kernel object directory is
#    cached between CI runs, and objects built by clang and by GCC cannot be mixed; the
#    compiler is not a make dependency, so nothing else would notice the change.
TOOLCHAIN_STAMP="$BUILD_DIR/downloads/.sakura-toolchain"
WANTED_TOOLCHAIN=clang
if grep -q '^deviceinfo_kernel_clang_compile="\(false\|0\)"' "$ROOT/deviceinfo"; then
    WANTED_TOOLCHAIN=gcc
fi
if [ -d "$KERNEL_OBJ_DIR" ] && [ "$(cat "$TOOLCHAIN_STAMP" 2>/dev/null)" != "$WANTED_TOOLCHAIN" ]; then
    echo "==> Kernel objects were not built with $WANTED_TOOLCHAIN (or unknown); rebuilding them"
    rm -rf "$KERNEL_OBJ_DIR"
fi

# 5. real build.
echo "==> Building kernel + boot image"
"$BUILD_TOOLS_DIR/build.sh" -b "$BUILD_DIR" "$@"
printf '%s\n' "$WANTED_TOOLCHAIN" > "$TOOLCHAIN_STAMP"

# 6. Check the kernel that was just built, not the defconfig we hoped it would use.
#    include/generated/autoconf.h is what every translation unit compiled with, so it is the
#    authoritative check; the config embedded in the image is reported next to it so a
#    discrepancy between the two is visible in the log instead of being guessed at.
if [ -f "$KERNEL_IMAGE" ]; then
    echo "==> Kernel config seen by the compiler"
    grep -E '^CONFIG_DEVTMPFS=|^# CONFIG_DEVTMPFS|^CONFIG_OVERLAY_FS=|^# CONFIG_OVERLAY_FS|^CONFIG_USER_NS=|^# CONFIG_USER_NS' \
        "$KERNEL_OBJ_DIR/.config" | sed 's/^/    .config: /' || true
    grep -E 'CONFIG_DEVTMPFS |CONFIG_OVERLAY_FS |CONFIG_USER_NS ' \
        "$KERNEL_OBJ_DIR/include/generated/autoconf.h" | sed 's/^/    autoconf.h: /' || true
    "$ROOT/scripts/verify-kernel-config.sh" "$KERNEL_OBJ_DIR/include/generated/autoconf.h" \
        || { echo "==> The kernel that was compiled does not support Ubuntu Touch; refusing to package it" >&2; exit 1; }
    echo "==> Kernel build provenance"
    ls -l --time-style=full-iso "$KERNEL_OBJ_DIR/vmlinux" "$KERNEL_OBJ_DIR/.config" \
        "$KERNEL_OBJ_DIR/include/config/auto.conf" "$KERNEL_OBJ_DIR/include/generated/autoconf.h" \
        "$KERNEL_IMAGE" 2>&1 | sed 's/^/    /'
    echo "    auto.conf DEVTMPFS: $(grep -c '^CONFIG_DEVTMPFS=y' "$KERNEL_OBJ_DIR/include/config/auto.conf" 2>/dev/null || true)"
    echo "    vmlinux devtmpfs_init symbols: $(readelf -sW "$KERNEL_OBJ_DIR/vmlinux" 2>/dev/null | grep -c devtmpfs_init || true)"
    echo "    vmlinux ovl_fill_super symbols: $(readelf -sW "$KERNEL_OBJ_DIR/vmlinux" 2>/dev/null | grep -c ovl_fill_super || true)"
    echo "==> Kernel config embedded in $(basename "$KERNEL_IMAGE")"
    "$ROOT/scripts/verify-kernel-config.sh" "$KERNEL_IMAGE" "$BUILD_DIR/downloads/$KERNEL_DIR_NAME" \
        || { echo "==> The kernel inside $(basename "$KERNEL_IMAGE") does not carry the Halium options; refusing to package it" >&2; exit 1; }
else
    echo "==> $KERNEL_IMAGE not built (clone-only run?), skipping the kernel config check"
fi

mkdir -p "$ROOT/out"
if [ -f "$BUILD_DIR/tmp/partitions/boot.img" ]; then
    cp -f "$BUILD_DIR/tmp/partitions/boot.img" "$ROOT/out/boot.img"
    # The kernel checks above cannot see what make-bootimage.sh put into the ramdisk, so
    # verify the finished image too: console, DTBs, embedded config and the pstore hook.
    python3 "$ROOT/scripts/verify-bootimg.py" "$ROOT/out/boot.img" \
        || { echo "==> out/boot.img failed verification; refusing to package it" >&2; exit 1; }
fi

echo
echo "==> Done"
ls -lh "$ROOT/out" 2>/dev/null || true
echo "Next: ./scripts/fetch-prebuilts.sh && sudo ./scripts/make-rootfs-image.sh && ./scripts/build-zip.sh"
