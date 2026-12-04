#!/usr/bin/env bash
#
# Merge device/halium.config into the kernel's sakura_defconfig.
#
# The upstream build tools run `make <defconfig>` and know nothing about extra config
# fragments, so the fragment has to live inside the defconfig file itself.
#
# A defconfig is read top to bottom and the last assignment for a symbol wins
# (scripts/kconfig/confdata.c, conf_read_simple prints "override: reassigning to symbol
# X" and keeps the later value), so simply appending the fragment should be enough. It
# was not: every release up to and including v0.1.2 was built from the untouched
# LineageOS defconfig, so the boot images shipped without CONFIG_DEVTMPFS, CONFIG_USER_NS,
# CONFIG_MEMCG, CONFIG_OVERLAY_FS, CONFIG_VETH and CONFIG_SYSVIPC and could never boot
# (evidence and reasoning in docs/PORTING_LOG.md, "v0.1.3").
#
# So this script no longer relies on that ordering. It removes every earlier assignment
# of a symbol the fragment sets, then appends the fragment, then checks that each symbol
# is now assigned exactly once, with the fragment's value. scripts/verify-kernel-config.sh
# checks the same list again inside the compiled kernel, which is the only place that
# cannot lie.
#
# Usage: scripts/prepare-kernel-config.sh [build-dir]
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${1:-${BUILD_DIR:-$ROOT/workdir}}"
FRAGMENT="$ROOT/device/halium.config"

# shellcheck source=/dev/null
source "$ROOT/deviceinfo"

# The build tools clone into <downloads>/<basename of kernel_source> (minus .git).
KERNEL_DIR_NAME="$(basename "${deviceinfo_kernel_source}")"
KERNEL_DIR_NAME="${KERNEL_DIR_NAME%.git}"
KERNEL_DIR="$BUILD_DIR/downloads/$KERNEL_DIR_NAME"
DEFCONFIG="$KERNEL_DIR/arch/arm64/configs/${deviceinfo_kernel_defconfig%% *}"

if [ ! -f "$DEFCONFIG" ]; then
    echo "prepare-kernel-config: $DEFCONFIG not found." >&2
    echo "Run './build.sh -c' first to clone the kernel source." >&2
    exit 1
fi
if [ ! -f "$FRAGMENT" ]; then
    echo "prepare-kernel-config: $FRAGMENT is missing." >&2
    exit 1
fi

MARK_BEGIN="# >>> ubuntu-touch-sakura halium.config >>>"
MARK_END="# <<< ubuntu-touch-sakura halium.config <<<"

# 1. Drop a previously injected block. It is always the tail of the file, so truncate from
#    the marker onwards (walking back over the blank separator line) instead of relying on
#    a sed range, which would leave one more blank line behind on every run.
if grep -qF "$MARK_BEGIN" "$DEFCONFIG"; then
    LINE="$(grep -nF "$MARK_BEGIN" "$DEFCONFIG" | head -n1 | cut -d: -f1)"
    START="$LINE"
    while [ "$START" -gt 1 ] && [ -z "$(sed -n "$((START - 1))p" "$DEFCONFIG")" ]; do
        START=$((START - 1))
    done
    sed -i "${START},\$d" "$DEFCONFIG"
fi

# 2. The options the fragment forces, comments stripped.
FRAG_LINES=()
while IFS= read -r line; do
    FRAG_LINES+=("$line")
done < <(grep -vE '^[[:space:]]*(#|$)' "$FRAGMENT")

if [ "${#FRAG_LINES[@]}" -eq 0 ]; then
    echo "prepare-kernel-config: $FRAGMENT contains no options" >&2
    exit 1
fi

# 3. Remove every earlier assignment of those symbols, in both spellings the kernel uses:
#       CONFIG_FOO=y
#       # CONFIG_FOO is not set
SYMS=()
for line in "${FRAG_LINES[@]}"; do
    sym="${line%%=*}"
    case "$sym" in
        CONFIG_?*) ;;
        *) echo "prepare-kernel-config: cannot parse '$line' in $FRAGMENT" >&2; exit 1 ;;
    esac
    SYMS+=("$sym")
done

ALT="$(printf '%s|' "${SYMS[@]}")"
ALT="${ALT%|}"

grep -vE "^# (${ALT}) is not set$|^(${ALT})=" "$DEFCONFIG" > "$DEFCONFIG.merge.tmp"
cat "$DEFCONFIG.merge.tmp" > "$DEFCONFIG"
rm -f "$DEFCONFIG.merge.tmp"

# 4. Append the fragment as a marked block.
{
    echo ""
    echo "$MARK_BEGIN"
    echo "# Generated from device/halium.config by scripts/prepare-kernel-config.sh"
    printf '%s\n' "${FRAG_LINES[@]}"
    echo "$MARK_END"
} >> "$DEFCONFIG"

# 5. Assert the result: one assignment per symbol, and it is the fragment's line.
ERRORS=0
for line in "${FRAG_LINES[@]}"; do
    sym="${line%%=*}"
    count="$(grep -cE "^#? ?${sym}(=| is not set)" "$DEFCONFIG" || true)"
    last="$(grep -E "^#? ?${sym}(=| is not set)" "$DEFCONFIG" | tail -n1)"
    if [ "$count" != "1" ] || [ "$last" != "$line" ]; then
        echo "prepare-kernel-config: $sym is assigned $count time(s), last line: '$last'" >&2
        ERRORS=$((ERRORS + 1))
    fi
done

if [ "$ERRORS" -ne 0 ]; then
    echo "prepare-kernel-config: the defconfig merge did not produce one assignment per option" >&2
    exit 1
fi

echo "==> Merged ${#FRAG_LINES[@]} config options into $DEFCONFIG (one assignment each)"
for sym in CONFIG_DEVTMPFS CONFIG_DEVTMPFS_MOUNT CONFIG_OVERLAY_FS CONFIG_USER_NS \
           CONFIG_MEMCG CONFIG_VETH CONFIG_SYSVIPC CONFIG_CGROUP_DEVICE; do
    printf '    %s=%s\n' "$sym" "$(grep -E "^${sym}=" "$DEFCONFIG" | tail -n1 | cut -d= -f2)"
done

# Sanity check: the options Halium cannot boot without.
for opt in CONFIG_ANDROID_BINDER_IPC CONFIG_SECURITY_SELINUX CONFIG_CONFIGFS_FS \
           CONFIG_DEVTMPFS CONFIG_OVERLAY_FS CONFIG_UTS_NS CONFIG_PID_NS; do
    if ! grep -q "^${opt}=y" "$DEFCONFIG"; then
        echo "prepare-kernel-config: warning: $opt is not enabled after the merge" >&2
    fi
done
