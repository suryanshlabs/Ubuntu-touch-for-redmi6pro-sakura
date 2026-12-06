#!/usr/bin/env bash
#
# Assert that a kernel config really contains the options a Halium 9 / Ubuntu Touch
# userspace needs, and fail loudly when it does not.
#
# Why this exists: releases v0.1.0 - v0.1.2 shipped a boot image built from the stock
# LineageOS defconfig. The build "succeeded", the zip installed, and the phone never got
# past the MI logo, because the kernel had no devtmpfs (the initramfs cannot start), no
# overlayfs (Ubuntu Touch mounts its root read-only through it), no user namespaces,
# cgroups or veth (the Android container cannot come up) and no SysV IPC. See
# docs/PORTING_LOG.md, "v0.1.3".
#
# A *.config file is looked up directly; anything else is treated as a kernel image
# (Image or Image.gz-dtb) and its embedded config is extracted with the kernel tree's own
# scripts/extract-ikconfig.
#
# Usage:
#   scripts/verify-kernel-config.sh <config-or-image> [kernel source dir]
#
set -uo pipefail

KERNEL_DIR="${2:-workdir/downloads/kernel_xiaomi_msm8953}"
TARGET="${1:-}"

if [ -z "$TARGET" ]; then
    echo "usage: $0 <config-or-image> [kernel source dir]" >&2
    exit 2
fi
if [ ! -f "$TARGET" ]; then
    echo "verify-kernel-config: $TARGET does not exist" >&2
    exit 2
fi

WORK="$(mktemp)"
trap 'rm -f "$WORK"' EXIT

# Three accepted inputs:
#   *.config / .config       CONFIG_FOO=y assignments
#   include/generated/autoconf.h   #define CONFIG_FOO 1 - what every translation unit
#                             actually compiled with, so this is the authoritative one
#   a kernel image           config only inside a gzipped ikconfig blob
if grep -qE '^#define CONFIG_[A-Za-z0-9_]+' "$TARGET" 2>/dev/null; then
    # Translate the preprocessor header back into .config spelling.
    sed -n 's/^#define \(CONFIG_[A-Za-z0-9_]*\) 1$/\1=y/p' "$TARGET" > "$WORK"
    sed -n 's/^#define \(CONFIG_[A-Za-z0-9_]*\) "\(.*\)"$/\1="\2"/p' "$TARGET" >> "$WORK"
elif grep -qE '^CONFIG_[A-Za-z0-9_]+=' "$TARGET" 2>/dev/null || \
   head -n 3 "$TARGET" | grep -q 'Automatically generated file'; then
    cp -f "$TARGET" "$WORK"
else
    if [ ! -f "$KERNEL_DIR/scripts/extract-ikconfig" ]; then
        echo "verify-kernel-config: missing $KERNEL_DIR/scripts/extract-ikconfig" >&2
        exit 2
    fi
    if ! bash "$KERNEL_DIR/scripts/extract-ikconfig" "$TARGET" > "$WORK" 2>/dev/null \
       || [ ! -s "$WORK" ]; then
        echo "verify-kernel-config: no embedded config in $TARGET" >&2
        echo "  (CONFIG_IKCONFIG is disabled, or the image is not a kernel)" >&2
        exit 1
    fi
fi

# Every option here has a reason; the first group is what the Halium initramfs and the
# Ubuntu Touch root filesystem need before userspace can exist at all.
# Console: see device/halium.config. Without VT the Halium initramfs cannot open
# /dev/console for the run-init hand-off, and the panel keeps the bootloader's logo.
REQUIRED=(
    CONFIG_VT=y
    CONFIG_VT_CONSOLE=y
    CONFIG_FRAMEBUFFER_CONSOLE=y
    CONFIG_DEVTMPFS=y
    CONFIG_DEVTMPFS_MOUNT=y
    CONFIG_TMPFS=y
    CONFIG_TMPFS_XATTR=y
    CONFIG_EXT4_FS=y
    CONFIG_EXT4_FS_SECURITY=y
    CONFIG_BLK_DEV_LOOP=y
    CONFIG_CONFIGFS_FS=y
    CONFIG_OVERLAY_FS=y
    CONFIG_NAMESPACES=y
    CONFIG_UTS_NS=y
    CONFIG_PID_NS=y
    CONFIG_IPC_NS=y
    CONFIG_NET_NS=y
    CONFIG_USER_NS=y
    CONFIG_SYSVIPC=y
    CONFIG_CGROUPS=y
    CONFIG_CGROUP_DEVICE=y
    CONFIG_MEMCG=y
    CONFIG_VETH=y
    CONFIG_ANDROID=y
    CONFIG_ANDROID_BINDER_IPC=y
    CONFIG_ASHMEM=y
    CONFIG_SECURITY_SELINUX=y
    # GPU/display: the Android KGSL + ION + MDSS path Mir's graphics-android2 platform
    # needs. There is no CONFIG_DRM on this tree, so these are the only GPU options that
    # matter; without them the port falls back to llvmpipe and Lomiri has no acceleration.
    CONFIG_QCOM_KGSL=y
    CONFIG_QCOM_KGSL_IOMMU=y
    CONFIG_ION=y
    CONFIG_ION_MSM=y
    CONFIG_DMA_SHARED_BUFFER=y
    CONFIG_SYNC_FILE=y
    CONFIG_FB=y
    CONFIG_FB_MSM=y
    CONFIG_FB_MSM_MDSS=y
    # Bluetooth: Ubuntu Touch's BlueBinder proxies the Android Bluetooth HAL to BlueZ
    # through the kernel VHCI driver. sakura_defconfig leaves both of these unset, and
    # this port ships no modules, so without them Bluetooth cannot work at all
    # (docs/HARDWARE_AUDIT.md). BT_LE covers BLE peripherals.
    CONFIG_BT_HCIVHCI=y
    CONFIG_BT_LE=y
    # BT_RFCOMM/BT_BNEP/BT_HIDP all depend on BT_BREDR, which sakura_defconfig turns off;
    # without BT_BREDR=y Kconfig drops them and the profiles silently do not exist.
    CONFIG_BT_BREDR=y
    CONFIG_BT_RFCOMM=y
    CONFIG_BT_RFCOMM_TTY=y
    CONFIG_BT_BNEP=y
    CONFIG_BT_HIDP=y
)

# Binder devices the libhybris/Android side expects (order-insensitive check).
REQUIRED_BINDER_DEVICES="binder,hwbinder,vndbinder"

MISSING=0
for opt in "${REQUIRED[@]}"; do
    if grep -qxF "$opt" "$WORK"; then
        printf '  ok      %s\n' "$opt"
    else
        printf '  MISSING %s\n' "$opt"
        MISSING=$((MISSING + 1))
    fi
done

BINDER_LINE="$(grep -E '^CONFIG_ANDROID_BINDER_DEVICES=' "$WORK" | tail -n1)"
BINDER_OK=1
IFS=',' read -r -a _want <<< "$REQUIRED_BINDER_DEVICES"
for dev in "${_want[@]}"; do
    case "$BINDER_LINE" in
        *"$dev"*) ;;
        *) BINDER_OK=0 ;;
    esac
done
if [ "$BINDER_OK" = "1" ]; then
    printf '  ok      %s\n' "$BINDER_LINE"
else
    printf '  MISSING CONFIG_ANDROID_BINDER_DEVICES must contain %s (found: %s)\n' \
        "$REQUIRED_BINDER_DEVICES" "${BINDER_LINE:-<unset>}"
    MISSING=$((MISSING + 1))
fi

echo
if [ "$MISSING" -ne 0 ]; then
    echo "verify-kernel-config: $MISSING required option(s) missing from $TARGET" >&2
    echo "  this kernel cannot boot Ubuntu Touch; refusing to package it" >&2
    exit 1
fi
echo "verify-kernel-config: all $((${#REQUIRED[@]} + 1)) checks passed for $TARGET"
