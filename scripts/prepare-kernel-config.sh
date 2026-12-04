#!/usr/bin/env bash
#
# Merge device/halium.config into the kernel's sakura_defconfig.
#
# The upstream build tools run `make <defconfig>` and know nothing about extra config
# fragments, so the fragment has to live inside the defconfig file itself.
#
# A defconfig is read top to bottom and the last assignment for a symbol wins
# (scripts/kconfig/confdata.c, conf_read_simple prints "override: reassigning to symbol
# X" and keeps the later value), so appending the fragment is enough. It also cannot hurt
# to be explicit, so this script removes every earlier assignment of a symbol the fragment
# sets, appends the fragment, and then checks that each symbol is now assigned exactly once,
# with the fragment's value.
#
# Note on a false alarm that cost several releases: the released boot images were audited
# with scripts/extract-ikconfig, which reads the config blob the kernel embeds for
# /proc/config.gz. This vendor tree hardcodes that blob's source to a *different* defconfig
# (see step 5), so the audit kept reporting the stock config even though the Halium options
# were compiled in. The kernel was never misconfigured; the way it reported its config was.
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

# 5. Make the kernel's embedded config (/proc/config.gz) tell the truth.
#
#    kernel/Makefile in this vendor tree reads:
#        $(obj)/config_data.gz: arch/arm64/configs/sakura-perf_defconfig FORCE
#    so the blob that ends up in the image - and that scripts/extract-ikconfig reads back
#    out of a boot image - is always sakura-perf_defconfig, whatever config the build
#    really used. Point it at the config that is actually compiled so on-device debugging
#    (and any later audit of a released boot.img) is not misled.
KERNEL_MAKEFILE="$KERNEL_DIR/kernel/Makefile"
if [ -f "$KERNEL_MAKEFILE" ]; then
    sed -i -E 's|^\$\(obj\)/config_data\.gz: .* FORCE$|$(obj)/config_data.gz: $(KCONFIG_CONFIG) FORCE|' \
        "$KERNEL_MAKEFILE"
    if ! grep -qF '$(obj)/config_data.gz: $(KCONFIG_CONFIG) FORCE' "$KERNEL_MAKEFILE"; then
        echo "prepare-kernel-config: could not point kernel/config_data.gz at the real .config" >&2
        exit 1
    fi
    echo "==> kernel/config_data.gz now embeds the .config that is actually built"
fi

# 6. Assert the result: one assignment per symbol, and it is the fragment's line.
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
