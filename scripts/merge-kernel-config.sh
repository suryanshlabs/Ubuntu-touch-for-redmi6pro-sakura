#!/usr/bin/env bash
#
# Fold device/halium.config into the .config that kbuild just generated.
#
# Called from inside the upstream build tools' build-kernel.sh, immediately after
# `make <defconfig>` and before the compile (build.sh inserts the call; see
# patch_build_tools there). Editing the defconfig file itself turned out not to reach the
# compiler on this toolchain - releases v0.1.0 - v0.1.2 shipped a stock LineageOS kernel
# that way (docs/PORTING_LOG.md, v0.1.3) - so the fragment is applied to the generated
# .config, which is what the compile actually reads, and then settled with olddefconfig
# so dependencies are resolved by Kconfig itself.
#
# Usage: scripts/merge-kernel-config.sh <kernel source dir> <object dir> [make options]
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KERNEL_DIR="${1:?kernel source dir}"
OUT="${2:?object dir}"
MAKEOPTS="${3:-}"
FRAGMENT="$ROOT/device/halium.config"
CONFIG="$OUT/.config"

if [ ! -f "$CONFIG" ]; then
    echo "merge-kernel-config: $CONFIG does not exist (defconfig step failed?)" >&2
    exit 1
fi

if "$ROOT/scripts/verify-kernel-config.sh" "$CONFIG" >/dev/null 2>&1; then
    echo "==> Kernel .config already carries the Halium options"
    exit 0
fi

FRAG_LINES=()
while IFS= read -r line; do
    FRAG_LINES+=("$line")
done < <(grep -vE '^[[:space:]]*(#|$)' "$FRAGMENT")

if [ "${#FRAG_LINES[@]}" -eq 0 ]; then
    echo "merge-kernel-config: $FRAGMENT contains no options" >&2
    exit 1
fi

ALT=""
for line in "${FRAG_LINES[@]}"; do
    sym="${line%%=*}"
    ALT="${ALT:+$ALT|}$sym"
done

echo "==> Merging ${#FRAG_LINES[@]} options from device/halium.config into $CONFIG"
grep -vE "^# (${ALT}) is not set$|^(${ALT})=" "$CONFIG" > "$CONFIG.merge.tmp" || true
cat "$CONFIG.merge.tmp" > "$CONFIG"
rm -f "$CONFIG.merge.tmp"
printf '%s\n' "${FRAG_LINES[@]}" >> "$CONFIG"

# Let Kconfig resolve dependencies and drop anything this kernel cannot enable.
echo "==> make olddefconfig"
# shellcheck disable=SC2086  # MAKEOPTS is a list of assignments on purpose
(cd "$KERNEL_DIR" && ARCH=arm64 make O="$OUT" $MAKEOPTS olddefconfig)

"$ROOT/scripts/verify-kernel-config.sh" "$CONFIG"
