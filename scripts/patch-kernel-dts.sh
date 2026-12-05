#!/usr/bin/env bash
#
# Instantiate the pstore/ramoops region the sakura device tree already reserves.
#
# Why: a phone that stops at the MI logo cannot be debugged from outside, and v0.1.0-v0.1.4
# produced no log at all - the kernel had no console (see device/halium.config) and pstore
# was empty. The vendor DTS reserves 1 MiB for pstore in sakura-general.dtsi:
#
#     pstore_reserve_mem: pstore_reserve_mem_region@0 {
#         compatible = "removed-dma-pool";
#         no-map;
#         reg = <0x0 0x9ff00000 0x0 0x00100000>;
#     };
#
# but nothing in this tree consumes it: CONFIG_PSTORE=y and CONFIG_PSTORE_RAM=y are set,
# yet no node has compatible = "ramoops", so the driver never probes and /sys/fs/pstore
# stays empty. This adds that node to the sakura .dts only (daisy shares the SoC, not the
# reserved-memory layout). Kernel console output, dmesg and pmsg then survive a crash or a
# reboot, and the initramfs overlay in device/ramdisk-overlay copies them to
# /data/pstore-logs on the next boot so they can be pulled from recovery.
#
# Idempotent: the marker comment keeps a second run from adding the node twice.
#
# Usage: scripts/patch-kernel-dts.sh [build-dir]
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${1:-${BUILD_DIR:-$ROOT/workdir}}"

# shellcheck source=/dev/null
source "$ROOT/deviceinfo"

KERNEL_DIR_NAME="$(basename "${deviceinfo_kernel_source}")"
KERNEL_DIR_NAME="${KERNEL_DIR_NAME%.git}"
KERNEL_DIR="$BUILD_DIR/downloads/$KERNEL_DIR_NAME"
DTS="$KERNEL_DIR/arch/arm64/boot/dts/qcom/msm8953-qrd-sku3-sakura.dts"
GENERAL="$KERNEL_DIR/arch/arm64/boot/dts/qcom/sakura/sakura-general.dtsi"
MARK="sakura-ut-ramoops"

if [ ! -f "$DTS" ]; then
    echo "patch-kernel-dts: $DTS not found." >&2
    echo "Run './build.sh -c' first to clone the kernel source." >&2
    exit 1
fi

if grep -qF "$MARK" "$DTS"; then
    echo "==> $(basename "$DTS") already carries the ramoops/pstore node"
    exit 0
fi

# The region only exists on the sakura variant; refuse to point ramoops at an address that
# is not reserved, because the kernel would then log into live memory.
if ! grep -q "pstore_reserve_mem" "$GENERAL" 2>/dev/null; then
    echo "patch-kernel-dts: $GENERAL has no pstore_reserve_mem region; refusing to guess" >&2
    exit 1
fi

cat >> "$DTS" <<'EOF'

/*
 * sakura-ut-ramoops: instantiate the 1 MiB pstore region the vendor DTS reserves at
 * 0x9ff00000, so kernel console/dmesg/pmsg logs survive a failed boot. Added by
 * scripts/patch-kernel-dts.sh; read them on the next boot from /data/pstore-logs
 * (see docs/BOOT_LOG_COLLECTION.md).
 */
/ {
	ramoops@9ff00000 {
		compatible = "ramoops";
		reg = <0x0 0x9ff00000 0x0 0x00100000>;
		record-size = <0x40000>;
		console-size = <0x40000>;
		pmsg-size = <0x40000>;
	};
};
EOF

if ! grep -qF "$MARK" "$DTS"; then
    echo "patch-kernel-dts: the ramoops node was not written to $DTS" >&2
    exit 1
fi

echo "==> Added the ramoops/pstore node to $(basename "$DTS") (region 0x9ff00000, 1 MiB)"
