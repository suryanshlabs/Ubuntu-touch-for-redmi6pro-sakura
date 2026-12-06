#!/usr/bin/env bash
#
# Source-level audit of the sakura (Redmi 6 Pro, MSM8953, Adreno 506) graphics stack.
#
# This does NOT prove that hardware acceleration works. It proves that the pieces the
# port ships are internally consistent and are the *right* pieces for a Halium 9 device:
#
#   kernel      KGSL + ION + FB_MSM_MDSS   (Android GPU path, not DRM/KMS)
#   userspace   libhybris EGL/GLES/gralloc -> vendor GPU HAL (from the Android 9 vendor
#               partition on the phone, not from this repo)
#   compositor  Mir graphics-android2 platform (UBports mir-android2-platform)
#   devices     /dev/kgsl-3d0 and /dev/ion reachable by the phablet user
#
# What it cannot check, because it needs the phone: whether the vendor libGLESv2 loads,
# whether EGL initialises against the Adreno 506 firmware, and whether Lomiri actually
# composites on the GPU. See docs/GPU_AUDIT.md.
#
# Usage:
#   scripts/verify-gpu-stack.sh                         # repo-level checks only
#   scripts/verify-gpu-stack.sh --config <config-or-image>
#   scripts/verify-gpu-stack.sh --rootfs <rootfs.img>    # uses debugfs, no mount needed
#   scripts/verify-gpu-stack.sh --config ... --rootfs ...
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG=""
ROOTFS=""
KERNEL_DIR="${KERNEL_DIR:-$ROOT/workdir/downloads/kernel_xiaomi_msm8953}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --config) CONFIG="${2:-}"; shift 2 ;;
        --rootfs) ROOTFS="${2:-}"; shift 2 ;;
        --kernel-dir) KERNEL_DIR="${2:-}"; shift 2 ;;
        --rules) RULES="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) echo "verify-gpu-stack: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

FAIL=0
WARN=0
pass() { printf '  ok      %s\n' "$1"; }
fail() { printf '  FAIL    %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  warn    %s\n' "$1"; WARN=$((WARN + 1)); }
note() { printf '  note    %s\n' "$1"; }

# has <haystack> <needle>: fixed-string membership without piping into `grep -q`.
# (`grep -q` in a pipeline aborts on SIGPIPE under `set -o pipefail` and turns a match
# into a spurious failure, which is exactly the kind of false alarm this script must not
# produce.)
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# Regex match on a captured string. A here-string is used instead of a pipe because
# `printf ... | grep -q` lets grep exit early, SIGPIPE kills printf, and `pipefail` then
# reports failure for a line that did match.
has_re() { grep -qE "$2" <<<"$1"; }

echo "== sakura GPU stack audit =="

# ---------------------------------------------------------------- 1. kernel fragment
FRAGMENT="$ROOT/device/halium.config"
echo "-- kernel config fragment ($FRAGMENT)"
if [ ! -f "$FRAGMENT" ]; then
    fail "device/halium.config is missing"
else
    # The Android GPU path this port depends on. Pinning it here means a defconfig change
    # in the vendor kernel cannot silently drop GPU support.
    for opt in CONFIG_QCOM_KGSL=y CONFIG_QCOM_KGSL_IOMMU=y CONFIG_ION=y \
               CONFIG_ION_MSM=y CONFIG_DMA_SHARED_BUFFER=y CONFIG_SYNC_FILE=y \
               CONFIG_FB=y CONFIG_FB_MSM=y CONFIG_FB_MSM_MDSS=y; do
        if grep -qxF "$opt" "$FRAGMENT"; then
            pass "$opt"
        else
            fail "$opt is not pinned in device/halium.config (the GPU path can regress)"
        fi
    done
    # The wrong path for this device: Mesa's freedreno/turnip need DRM_MSM, which this
    # 4.9 vendor tree does not provide. Enabling it would promise acceleration the
    # userspace cannot deliver.
    if grep -qE '^CONFIG_DRM_MSM=y' "$FRAGMENT"; then
        fail "device/halium.config enables CONFIG_DRM_MSM, unsupported by this vendor tree"
    else
        pass "no CONFIG_DRM_MSM (correct: this port uses KGSL, not DRM/freedreno)"
    fi
fi

# ---------------------------------------------------------------- 2. udev rules
RULES="${RULES:-$ROOT/device/overlay/system/usr/lib/udev/rules.d/70-sakura.rules}"
echo "-- udev rules ($RULES)"
if [ ! -f "$RULES" ]; then
    fail "70-sakura.rules is missing"
else
    # Only real rules count: this file documents the bugs it fixes in comments, and a
    # check that reads comments would report the very strings it is looking for.
    RULE_TEXT="$(grep -vE '^[[:space:]]*(#|$)' "$RULES")"

    # drivers/gpu/msm/kgsl.c calls class_create(THIS_MODULE, "kgsl"), so the GPU node is in
    # the "kgsl" class. A rule matching only SUBSYSTEM=="graphics" never fires for it.
    if has_re "$RULE_TEXT" '^KERNEL=="kgsl-3d0"'; then
        pass 'a rule matches /dev/kgsl-3d0 by kernel name'
    else
        fail 'no KERNEL=="kgsl-3d0" rule: the GPU node would stay root-only'
    fi
    if has_re "$RULE_TEXT" 'SUBSYSTEM=="graphics".*kgsl'; then
        fail 'a rule matches kgsl via SUBSYSTEM=="graphics", but KGSL registers class "kgsl"'
    else
        pass 'no SUBSYSTEM=="graphics" match for kgsl'
    fi
    if has_re "$RULE_TEXT" '^KERNEL=="ion"'; then
        pass 'a rule exposes /dev/ion to the graphics group'
    else
        fail 'no rule for /dev/ion: gralloc buffers would stay root-only'
    fi
    # The group must exist in the rootfs. Ubuntu Touch ships android_graphics and render;
    # it has no "graphics" group, so GROUP="graphics" would leave the node root-only.
    if has_re "$RULE_TEXT" 'GROUP="graphics"'; then
        fail 'a rule uses GROUP="graphics", which does not exist in the Ubuntu Touch rootfs'
    else
        pass 'no rule references a nonexistent "graphics" group'
    fi
fi

# ---------------------------------------------------------------- 3. rootfs
if [ -n "$ROOTFS" ]; then
    echo "-- rootfs ($ROOTFS)"
    if [ ! -f "$ROOTFS" ]; then
        fail "$ROOTFS does not exist"
    elif ! command -v debugfs >/dev/null 2>&1; then
        warn "debugfs is not installed; skipping rootfs inspection"
    else
        LIBDIR=/usr/lib/aarch64-linux-gnu
        # `debugfs ls` prints several names per line; `ls -l` prints one entry per line.
        lsdir() { debugfs -R "ls -l $1" "$ROOTFS" 2>/dev/null; }
        catfile() { debugfs -R "cat $1" "$ROOTFS" 2>/dev/null; }

        SERVER_PLATFORMS="$(lsdir "$LIBDIR/mir1/server-platform")"
        LIBS="$(lsdir "$LIBDIR")"
        DRI="$(lsdir "$LIBDIR/dri")"
        # Not named GROUPS: that is a readonly bash built-in array, so the assignment
        # would be silently ignored and every group check would fail.
        GROUPDB="$(catfile /etc/group)"
        DEVI="$(catfile /etc/deviceinfo/devices/sakura.yaml)"

        # Mir's Halium platform plugin: without it Lomiri has no GPU/display backend.
        if has "$SERVER_PLATFORMS" "graphics-android2"; then
            pass "Mir server platform: graphics-android2 (libhybris/Android HWC)"
        else
            fail "Mir has no graphics-android2 platform plugin: Lomiri cannot use the GPU"
        fi

        # libhybris EGL/GLES/gralloc shims that reach the vendor GPU HAL.
        for lib in libEGL_libhybris.so.0 libGLESv2_libhybris.so.2 libgralloc.so.1 \
                   libhybris-common.so.1; do
            if has "$LIBS" "$lib"; then
                pass "libhybris: $lib"
            else
                fail "libhybris: $lib is missing (no EGL/GLES/gralloc path to the vendor HAL)"
            fi
        done

        # EGL vendor selection: glvnd loads these in lexical order, so the libhybris entry
        # must sort before Mesa's or Mesa gets picked first.
        HYBRIS_JSON="$(catfile /usr/share/glvnd/egl_vendor.d/10_libhybris.json)"
        if has "$HYBRIS_JSON" "libEGL_libhybris.so.0"; then
            pass "EGL vendor: 10_libhybris.json points at libEGL_libhybris.so.0"
        else
            fail "EGL vendor: 10_libhybris.json is missing or does not point at libhybris"
        fi
        if has "$(lsdir /usr/share/glvnd/egl_vendor.d)" "50_mesa.json"; then
            note "50_mesa.json also present (loaded after libhybris; Mesa is the fallback)"
        fi

        # Groups the udev rules depend on.
        for grp in android_graphics video; do
            if has_re "$GROUPDB" "^${grp}:"; then
                pass "rootfs has group $grp"
            else
                fail "rootfs has no $grp group, so the udev rules cannot grant access"
            fi
        done
        if has_re "$GROUPDB" '^graphics:'; then
            note "rootfs also defines a graphics group (rules may use it)"
        fi

        # Acceleration must not be switched off for this device.
        if has_re "$DEVI" 'disable_hardware_acceleration|Acceleration: *false'; then
            fail "sakura.yaml disables hardware acceleration"
        elif [ -n "$DEVI" ]; then
            pass "sakura.yaml does not disable hardware acceleration"
        else
            warn "sakura.yaml is missing; deviceinfo would fall back to defaults"
        fi

        # The DRM story: a render node would mean the mainline path. It is absent here, and
        # that is expected rather than a fault.
        note "no /dev/dri is expected: the kernel is built without CONFIG_DRM"
        if has "$DRI" "msm_dri.so"; then
            note "mesa msm_dri.so present but unusable without DRM_MSM (software path only)"
        fi
        if has "$DRI" "swrast_dri.so"; then
            pass "software fallback available: mesa swrast_dri.so (llvmpipe)"
        else
            warn "mesa swrast_dri.so missing: no software fallback if the GPU path fails"
        fi
    fi
fi

# ---------------------------------------------------------------- 4. built kernel config
if [ -n "$CONFIG" ]; then
    echo "-- kernel config ($CONFIG)"
    if [ ! -f "$CONFIG" ]; then
        fail "$CONFIG does not exist"
    else
        TMPCFG="$(mktemp)"
        # Reuse the existing extractor so .config, autoconf.h and boot images all work.
        if grep -qE '^CONFIG_[A-Za-z0-9_]+=' "$CONFIG" 2>/dev/null; then
            cp -f "$CONFIG" "$TMPCFG"
        elif grep -qE '^#define CONFIG_' "$CONFIG" 2>/dev/null; then
            sed -n 's/^#define \(CONFIG_[A-Za-z0-9_]*\) 1$/\1=y/p' "$CONFIG" > "$TMPCFG"
        elif [ -f "$KERNEL_DIR/scripts/extract-ikconfig" ]; then
            bash "$KERNEL_DIR/scripts/extract-ikconfig" "$CONFIG" > "$TMPCFG" 2>/dev/null
        fi
        if [ ! -s "$TMPCFG" ]; then
            warn "could not read a config out of $CONFIG"
        else
            for opt in CONFIG_QCOM_KGSL=y CONFIG_ION_MSM=y CONFIG_FB_MSM_MDSS=y \
                       CONFIG_DMA_SHARED_BUFFER=y; do
                if grep -qxF "$opt" "$TMPCFG"; then
                    pass "kernel: $opt"
                else
                    fail "kernel: $opt is not set (no GPU acceleration possible)"
                fi
            done
            if grep -qxF '# CONFIG_DRM is not set' "$TMPCFG" || ! grep -qE '^CONFIG_DRM=' "$TMPCFG"; then
                pass "kernel: no DRM (expected for KGSL: no /dev/dri, no freedreno)"
            else
                warn "kernel: CONFIG_DRM is enabled; check it is not DRM_MSM fighting KGSL"
            fi
        fi
        rm -f "$TMPCFG"
    fi
fi

echo
if [ "$FAIL" -ne 0 ]; then
    echo "verify-gpu-stack: $FAIL problem(s) found, $WARN warning(s)"
    echo "  This is a source-level audit only; it cannot prove hardware acceleration."
    exit 1
fi
echo "verify-gpu-stack: source-level checks passed ($WARN warning(s))"
echo "  Hardware acceleration is NOT verified by this script: it needs a physical sakura."
echo "  On the device check /dev/kgsl-3d0, eglinfo, dmesg | grep -i kgsl and"
echo "  journalctl -u lomiri. See docs/GPU_AUDIT.md."
exit 0
