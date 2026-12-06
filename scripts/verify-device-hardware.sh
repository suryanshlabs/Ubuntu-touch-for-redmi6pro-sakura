#!/usr/bin/env bash
#
# Full-device source-level audit for Ubuntu Touch 24.04 on the Xiaomi Redmi 6 Pro
# (sakura, MSM8953, Adreno 506, Halium 9).
#
# This is the Level A/B half of docs/HARDWARE_AUDIT.md: it checks that the kernel config
# this port builds, the udev rules it installs, and the rootfs it ships actually contain
# the pieces each hardware subsystem needs. It is NOT a hardware test. A subsystem marked
# `ok` here is "the port ships the right pieces", never "it works on the phone".
# Level C (docs/DEVICE_TEST_CHECKLIST.md) needs a physical sakura and cannot be run here.
#
# Usage:
#   scripts/verify-device-hardware.sh                       # repo-level checks
#   scripts/verify-device-hardware.sh --rootfs out/rootfs.img
#   scripts/verify-device-hardware.sh --config <config|boot.img> --rootfs out/rootfs.img
#   scripts/verify-device-hardware.sh --device-tar out/device_sakura.tar.xz
#
# --rootfs accepts an ext4 image (read with debugfs, no mount, no root) or a directory.
# --config accepts a .config, include/generated/autoconf.h, or an Android boot image.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG=""
ROOTFS=""
BOOT=""
DEVICE_TAR=""
RULES="${RULES:-$ROOT/device/overlay/system/usr/lib/udev/rules.d/70-sakura.rules}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --config)     CONFIG="${2:-}"; shift 2 ;;
        --rootfs)     ROOTFS="${2:-}"; shift 2 ;;
        --boot)       BOOT="${2:-}"; shift 2 ;;
        --device-tar) DEVICE_TAR="${2:-}"; shift 2 ;;
        --rules)      RULES="${2:-}"; shift 2 ;;
        -h|--help)    sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "verify-device-hardware: unknown argument '$1'" >&2; exit 2 ;;
    esac
done

FAIL=0
WARN=0
pass() { printf '  ok      %s\n' "$1"; }
fail() { printf '  FAIL    %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  warn    %s\n' "$1"; WARN=$((WARN + 1)); }
note() { printf '  note    %s\n' "$1"; }

# Fixed-string / regex membership without `printf | grep -q`: under `set -o pipefail` the
# early-exiting grep sends SIGPIPE to printf and turns a match into a failure.
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
has_re() { grep -qE "$2" <<<"$1"; }

echo "== sakura full-device audit (source level) =="
echo "   evidence-based only; no physical device is involved"

# =============================================================== 1. kernel fragment
echo "-- kernel config fragment (device/halium.config)"
FRAGMENT="$ROOT/device/halium.config"
if [ ! -f "$FRAGMENT" ]; then
    fail "device/halium.config is missing"
else
    # Options that contain a *defect found in this audit* must be pinned here, not merely
    # inherited from a defconfig that can change under us. Every driver in this port is
    # built in (no modules are shipped), so a dropped option is a dead subsystem.
    for opt in CONFIG_BT_HCIVHCI=y CONFIG_BT_LE=y CONFIG_BT_BREDR=y \
               CONFIG_BT_RFCOMM=y CONFIG_BT_BNEP=y CONFIG_BT_HIDP=y \
               CONFIG_QCOM_KGSL=y CONFIG_ION_MSM=y \
               CONFIG_FB_MSM_MDSS=y CONFIG_ANDROID_BINDER_IPC=y CONFIG_OVERLAY_FS=y; do
        if grep -qxF "$opt" "$FRAGMENT"; then
            pass "fragment pins $opt"
        else
            fail "fragment does not pin $opt (the subsystem can silently disappear)"
        fi
    done
    if grep -qE '^CONFIG_DRM_MSM=y' "$FRAGMENT"; then
        fail "fragment enables CONFIG_DRM_MSM: unsupported by this vendor tree, would fight KGSL"
    else
        pass "fragment does not enable CONFIG_DRM_MSM (KGSL is the GPU path here)"
    fi
fi

# =============================================================== 2. udev rules
echo "-- udev rules ($RULES)"
RULE_TEXT=""
if [ ! -f "$RULES" ]; then
    fail "70-sakura.rules is missing"
else
    # Comments document the bugs this file fixes; a checker that read them would match
    # the very strings it looks for.
    RULE_TEXT="$(grep -vE '^[[:space:]]*(#|$)' "$RULES")"

    has_re "$RULE_TEXT" '^KERNEL=="kgsl-3d0"' \
        && pass "kgsl-3d0 matched by kernel name (KGSL's class is \"kgsl\", not \"graphics\")" \
        || fail 'no KERNEL=="kgsl-3d0" rule: the GPU node stays root-only'
    has_re "$RULE_TEXT" '^KERNEL=="ion"' \
        && pass "/dev/ion exposed (gralloc buffers)" \
        || fail "no /dev/ion rule: gralloc allocation stays root-only"
    has_re "$RULE_TEXT" 'SUBSYSTEM=="graphics".*kgsl' \
        && fail 'kgsl matched through SUBSYSTEM=="graphics", which never fires for it' \
        || pass "no dead SUBSYSTEM==\"graphics\" match for kgsl"

    # The empty-group class of bug. `input` (121) and `render` (125) exist in the Ubuntu
    # Touch rootfs with no members; assigning a node to them removes it from phablet.
    if has_re "$RULE_TEXT" 'GROUP="(input|render)"'; then
        fail 'a rule uses GROUP="input"/"render", which have no members in the UT rootfs'
    else
        pass "no rule assigns a node to an empty group"
    fi
    # The FPC driver exports sysfs only; a SUBSYSTEM=="fpc1020" rule can never match.
    if has_re "$RULE_TEXT" 'SUBSYSTEM=="fpc1020"'; then
        fail 'SUBSYSTEM=="fpc1020" is dead: the FPC driver creates no device node'
    else
        pass "no dead SUBSYSTEM==\"fpc1020\" rule"
    fi
    # Never steal an assignment Halium already made for input. 65-android.rules sets
    # event* to android_input; udev applies the last matching assignment, so a later rule
    # with another group silently takes the touchscreen away from phablet.
    EVENT_GROUPS="$(printf '%s\n' "$RULE_TEXT" | grep 'KERNEL=="event\*"' | grep -oE 'GROUP="[^"]+"' | cut -d'"' -f2)"
    if [ -z "$EVENT_GROUPS" ]; then
        pass "no event* rule here (65-android.rules keeps android_input)"
    elif [ "$EVENT_GROUPS" = "android_input" ]; then
        pass "event* keeps Halium's android_input group"
    else
        fail "event* is reassigned to GROUP=\"$EVENT_GROUPS\", which drops phablet's touch access"
    fi
fi

# =============================================================== 3. rootfs
if [ -n "$ROOTFS" ]; then
    echo "-- rootfs ($ROOTFS)"
    RF_KIND=""
    if [ -d "$ROOTFS" ]; then
        RF_KIND=dir
    elif [ -f "$ROOTFS" ] && command -v debugfs >/dev/null 2>&1; then
        RF_KIND=img
    elif [ -f "$ROOTFS" ]; then
        warn "debugfs is not installed; cannot inspect $ROOTFS"
    else
        fail "$ROOTFS does not exist"
    fi

    if [ "$RF_KIND" = dir ] || [ "$RF_KIND" = img ]; then
        catfile() {
            case "$RF_KIND" in
                dir) cat "$ROOTFS$1" 2>/dev/null ;;
                img) debugfs -R "cat $1" "$ROOTFS" 2>/dev/null ;;
            esac
        }
        lsdir() {
            case "$RF_KIND" in
                dir) ls -l "$ROOTFS$1" 2>/dev/null ;;
                img) debugfs -R "ls -l $1" "$ROOTFS" 2>/dev/null ;;
            esac
        }

        GROUPDB="$(catfile /etc/group)"
        DPKG="$(catfile /var/lib/dpkg/status)"

        # ---- 3a. package set. Each one is a link in a hardware chain, not decoration.
        # name|why
        PKGS='
network-manager|Wi-Fi/mobile data configuration
wpasupplicant|WPA/WPA2 supplicant for the prima Wi-Fi driver
bluez|Bluetooth host stack
bluebinder|Android Bluetooth HAL bridge over /dev/vhci
ofono-binder-plugin|telephony via the Android RIL binder
ofono-binder-plugin-ext-qti|Qualcomm-specific RIL extensions
pulseaudio|audio server
sensorfw-qt5|sensor framework daemon (Android sensor HAL)
cameraplugin-aal|lomiri-camera-app backend for the Android camera HAL
lomiri-location-service-bin|GPS/location service (Android GNSS HAL)
usb-moded|USB gadget/OTG mode switching
repowerd|display, suspend and power management
upower|battery reporting
udisks2|storage, SD card and USB mass storage
lxc-android-config|Android container setup and partition mounting
lomiri|the UI shell itself
'
        echo "   packages"
        while IFS='|' read -r pkg why; do
            [ -n "$pkg" ] || continue
            if has_re "$DPKG" "^Package: ${pkg}$"; then
                pass "package $pkg ($why)"
            else
                fail "package $pkg is missing ($why)"
            fi
        done <<<"$PKGS"

        # One of the droid audio module generations is enough; the rootfs ships several.
        if has_re "$DPKG" '^Package: pulseaudio-modules-droid-(28|29|30|hidl)$'; then
            pass "package pulseaudio-modules-droid-* (Android audio HAL)"
        else
            fail "no pulseaudio-modules-droid-* package: the Android audio HAL cannot be used"
        fi

        # ---- 3b. udev groups referenced by the rules must exist AND have a member.
        echo "   udev groups"
        RULE_GROUPS="$(printf '%s\n' "$RULE_TEXT" | grep -oE 'GROUP="[^"]+"' | cut -d'"' -f2 | sort -u)"
        if [ -z "$RULE_GROUPS" ]; then
            warn "no GROUP= assignments found in $RULES"
        fi
        for grp in $RULE_GROUPS; do
            line="$(printf '%s\n' "$GROUPDB" | grep -E "^${grp}:" | head -n1)"
            if [ -z "$line" ]; then
                fail "rule group '$grp' does not exist in the rootfs /etc/group"
                continue
            fi
            members="$(printf '%s\n' "$line" | cut -d: -f4)"
            if [ -z "$members" ]; then
                fail "rule group '$grp' exists but has no members: the rule grants access to nobody"
            elif has_re "$members" '(^|,)phablet(,|$)'; then
                pass "group $grp exists and contains phablet"
            else
                pass "group $grp exists (members: $members)"
            fi
        done

        # ---- 3b2. the udev rules FILE inside the rootfs, not just its source in the
        # overlay. A build can integrate the device tarball and still ship a stale copy of
        # the rules: release v0.1.8 did exactly that, its rootfs.img carried the
        # pre-audit file while the repository already had the fix. Compare the installed
        # text against the audited source, and re-run the input checks on it.
        echo "   installed udev rules"
        INSTALLED_RULES=""
        INSTALLED_PATH=""
        for cand in /usr/lib/udev/rules.d/70-sakura.rules /lib/udev/rules.d/70-sakura.rules; do
            text="$(catfile "$cand")"
            if [ -n "$text" ]; then
                INSTALLED_RULES="$text"
                INSTALLED_PATH="$cand"
                break
            fi
        done
        if [ -z "$INSTALLED_RULES" ]; then
            fail "70-sakura.rules is not installed in the rootfs (every node it covers stays root-only)"
        else
            INSTALLED_TEXT="$(printf '%s\n' "$INSTALLED_RULES" | grep -vE '^[[:space:]]*(#|$)')"
            if [ "$INSTALLED_TEXT" = "$RULE_TEXT" ]; then
                pass "$INSTALLED_PATH is exactly the audited rules file"
            else
                fail "$INSTALLED_PATH differs from the audited source (stale overlay copy?)"
            fi
            # Restated against the shipped file: the fix has to survive into the image, not
            # only exist in the repository.
            has_re "$INSTALLED_TEXT" 'KERNEL=="event\*".*GROUP="android_input"' \
                && pass "rootfs: event* -> android_input (phablet keeps the touchscreen)" \
                || fail "rootfs: event* is not assigned android_input: touch is gone for phablet"
            if has_re "$INSTALLED_TEXT" 'GROUP="(input|render)"'; then
                fail "rootfs: a rule still assigns a node to the empty input/render group"
            fi
            has_re "$INSTALLED_TEXT" 'KERNEL=="kgsl-3d0".*GROUP="android_graphics"' \
                && pass "rootfs: kgsl-3d0 -> android_graphics" \
                || fail "rootfs: kgsl-3d0 is not exposed to android_graphics"
        fi

        # ---- 3c. services that must be installed and enabled, per subsystem.
        echo "   services"
        UNITS='
ofono.service|telephony
bluebinder.service|Bluetooth transport (/dev/vhci)
bluetooth-touch.service|device Bluetooth init hook
bluetooth.service|BlueZ
sensorfwd.service|sensors
repowerd.service|power/suspend
lxc-android-config.service|Android container
NetworkManager.service|networking
lomiri-location-service.service|GPS
usb-moded.service|USB/OTG
'
        while IFS='|' read -r unit why; do
            [ -n "$unit" ] || continue
            if has "$(lsdir /lib/systemd/system)" "$unit"; then
                pass "unit $unit present ($why)"
            else
                fail "unit $unit is missing ($why)"
            fi
        done <<<"$UNITS"

        WANTED="
multi-user.target.wants/bluebinder.service
multi-user.target.wants/ofono.service
multi-user.target.wants/bluetooth-touch.service
multi-user.target.wants/NetworkManager.service
multi-user.target.wants/wpa_supplicant.service
graphical.target.wants/sensorfwd.service
graphical.target.wants/repowerd.service
"
        for link in $WANTED; do
            if has "$(lsdir /etc/systemd/system/$(dirname "$link"))" "$(basename "$link")"; then
                pass "enabled: $link"
            else
                fail "not enabled: $link (the service exists but never starts)"
            fi
        done

        # ---- 3d. Android container / Halium integration.
        echo "   Halium integration"
        LXC="$(catfile /var/lib/lxc/android/config)"
        if has "$LXC" "lxc.mount.entry = tmpfs dev"; then
            pass "lxc config gives the container its own /dev"
        else
            warn "lxc config does not set up a container /dev; this rootfs may be a different generation"
        fi
        if has "$LXC" "lxc.hook.mount = /var/lib/lxc/android/mount.sh"; then
            pass "lxc mount hook present"
        else
            fail "lxc mount hook missing: Android init cannot be prepared"
        fi
        if has "$(catfile /etc/ofono/ril_subscription.conf)" "[ril_0]"; then
            pass "ofono RIL subscription configured ([ril_0])"
        else
            fail "ofono has no [ril_0] section: the modem is never brought up"
        fi
        if has "$(catfile /etc/pulse/touch.pa)" "module-droid-discover"; then
            pass "PulseAudio loads module-droid-discover (Android audio HAL)"
        else
            fail "PulseAudio does not load the droid module: no audio at all"
        fi
        if has "$(lsdir /)" "vendor"; then
            pass "/vendor exists (symlink to android/vendor: vendor HALs and firmware)"
        else
            fail "/vendor is missing: libhybris cannot find any vendor HAL"
        fi
        if has "$(lsdir /opt/halium-overlay)" "lib"; then
            pass "overlay store /opt/halium-overlay present (device tarball was integrated)"
        else
            fail "overlay store missing: make-rootfs-image.sh did not integrate the device tarball"
        fi

        # ---- 3e. stock-rootfs defects this port has to work around.
        echo "   zram swap"
        ZRAM="$(catfile /lib/systemd/system/zram-touch.service)"
        ZRAM_DROPIN="$(catfile /etc/systemd/system/zram-touch.service.d/override.conf)"
        DROPIN_TEXT="$(printf '%s\n' "$ZRAM_DROPIN" | grep -vE '^[[:space:]]*(#|$)')"
        if [ -z "$ZRAM" ]; then
            fail "zram-touch.service is missing from the rootfs: no compressed swap on 3 GB of RAM"
        elif has "$ZRAM" "Requisite=android-lxc-config.service"; then
            # The stock unit names a unit that does not exist; a Requisite that cannot be
            # loaded fails the whole start job, so zram never comes up. The drop-in has to
            # name the unit that really exists and keep the ordering consistent with it.
            if has "$(lsdir /lib/systemd/system)" "android-lxc-config.service"; then
                pass "zram-touch.service requisite resolves (android-lxc-config.service exists)"
            elif [ -z "$DROPIN_TEXT" ]; then
                fail "zram-touch.service Requisite=android-lxc-config.service does not exist and there is no drop-in"
            elif ! has "$DROPIN_TEXT" "Requisite=lxc-android-config.service"; then
                fail "zram drop-in does not set Requisite=lxc-android-config.service"
            elif has "$DROPIN_TEXT" "android-lxc-config.service"; then
                fail "zram drop-in still references android-lxc-config.service"
            else
                pass "zram drop-in resets Requisite to lxc-android-config.service"
                has "$DROPIN_TEXT" "After=lxc-android-config.service" \
                    && pass "zram drop-in also fixes After= (ordering matches the requisite)" \
                    || fail "zram drop-in fixes Requisite but not After: the start order is undefined"
            fi
        else
            pass "zram-touch.service has no dangling Requisite"
        fi
        ZRAM_ENABLED=0
        for d in /etc/systemd/system/multi-user.target.wants /etc/systemd/system/sysinit.target.wants; do
            if has "$(lsdir "$d")" "zram-touch.service"; then
                pass "zram-touch.service is enabled ($d/zram-touch.service)"
                ZRAM_ENABLED=1
                break
            fi
        done
        if [ "$ZRAM_ENABLED" -eq 0 ] && [ -n "$ZRAM" ]; then
            fail "zram-touch.service has no enable symlink: it is installed but never started"
        fi

        # Every enable symlink must resolve in the image. systemd skips a link whose target
        # is missing, so a dangling one silently disables what it looks like it enables.
        BROKEN=0
        for d in /etc/systemd/system/multi-user.target.wants \
                 /etc/systemd/system/graphical.target.wants \
                 /etc/systemd/system/sysinit.target.wants \
                 /etc/systemd/system/bluetooth.target.wants; do
            case "$RF_KIND" in
                dir)
                    for link in "$ROOTFS$d"/*; do
                        [ -L "$link" ] || continue
                        if [ ! -e "$link" ]; then
                            fail "broken enable symlink $d/$(basename "$link")"
                            BROKEN=$((BROKEN + 1))
                        fi
                    done
                    ;;
                img)
                    NAMES="$(debugfs -R "ls -l $d" "$ROOTFS" 2>/dev/null \
                        | awk '$2 ~ /^[0-9]*7[0-9][0-9]$/ && $NF != "." && $NF != ".." {print $NF}')"
                    for name in $NAMES; do
                        dest="$(debugfs -R "stat $d/$name" "$ROOTFS" 2>/dev/null \
                            | sed -n 's/.*Fast link dest: "\(.*\)"/\1/p')"
                        [ -n "$dest" ] || continue
                        if ! lsdir "$(dirname "$dest")" \
                             | awk -v n="$(basename "$dest")" '$NF == n { found = 1 } END { exit !found }'; then
                            fail "broken enable symlink $d/$name -> $dest (systemd skips it)"
                            BROKEN=$((BROKEN + 1))
                        fi
                    done
                    ;;
            esac
        done
        if [ "$BROKEN" -eq 0 ]; then
            pass "every enable symlink in the rootfs resolves"
        fi
    fi
fi

# =============================================================== 4. built kernel config
if [ -n "$CONFIG" ]; then
    echo "-- kernel config ($CONFIG)"
    TMPCFG="$(mktemp)"
    if [ ! -f "$CONFIG" ]; then
        fail "$CONFIG does not exist"
    elif grep -qE '^CONFIG_[A-Za-z0-9_]+=' "$CONFIG" 2>/dev/null; then
        cp -f "$CONFIG" "$TMPCFG"
    elif grep -qE '^#define CONFIG_' "$CONFIG" 2>/dev/null; then
        sed -n 's/^#define \(CONFIG_[A-Za-z0-9_]*\) 1$/\1=y/p' "$CONFIG" > "$TMPCFG"
    else
        # A boot image: pull the config and the DTB out of it.
        python3 - "$CONFIG" "$TMPCFG" "${BOOT:-/dev/null}" <<'PY' || fail "could not read a config out of $CONFIG"
import struct, sys, zlib
img_path, cfg_out = sys.argv[1], sys.argv[2]
data = open(img_path, 'rb').read()
if data[:8] != b'ANDROID!':
    sys.exit(1)
ksize = struct.unpack('<I', data[8:12])[0]
page = 2048
kern = data[page:page + ksize]
obj = zlib.decompressobj(16 + zlib.MAX_WBITS)
decompressed = obj.decompress(kern)
i = decompressed.find(b'IKCFG_ST')
if i < 0:
    sys.exit(1)
j = decompressed.find(b'IKCFG_ED', i)
open(cfg_out, 'wb').write(zlib.decompress(decompressed[i + 8:j], 16 + zlib.MAX_WBITS))
PY
    fi
    if [ ! -s "$TMPCFG" ]; then
        warn "could not read a config out of $CONFIG; skipping built-config checks"
    else
        # subsystem|option|reason
        BUILT='
Wi-Fi driver|CONFIG_PRONTO_WLAN|prima/pronto WLAN for the integrated WCNSS
Wi-Fi stack|CONFIG_CFG80211|cfg80211 netlink API NetworkManager needs
Bluetooth core|CONFIG_BT|BlueZ needs the kernel Bluetooth socket layer
Bluetooth transport|CONFIG_BT_HCIVHCI|bluebinder exposes the Android HAL over /dev/vhci
Bluetooth LE|CONFIG_BT_LE|BLE peripherals; unset = no BLE radio at all
Bluetooth BR/EDR|CONFIG_BT_BREDR|Classic Bluetooth base; RFCOMM/BNEP/HIDP depend on it
Bluetooth RFCOMM|CONFIG_BT_RFCOMM|serial/DUN profile (depends on BT_BREDR)
Bluetooth PAN/BNEP|CONFIG_BT_BNEP|network tethering profile (depends on BT_BREDR)
Bluetooth HID|CONFIG_BT_HIDP|input devices (depends on BT_BREDR && INPUT)
Audio|CONFIG_SND_SOC|ALSA SoC core for the WCD9335 (tasha) codec
Camera|CONFIG_MSM_CAMERA|Android camera HAL sensor driver
Sensors|CONFIG_SENSORS_SSC|/dev/sensors for sensorfw
Display|CONFIG_FB_MSM_MDSS|panel through MDSS framebuffer
GPU|CONFIG_QCOM_KGSL|Adreno 506 kernel driver
GPU memory|CONFIG_ION_MSM|ION buffer allocator
Touchscreen|CONFIG_TOUCHSCREEN_FT5446|FocalTech FT5446 panel digitizer
Charger|CONFIG_QPNP_SMB5|charger/PMIC driver
Battery|CONFIG_QPNP_FG_D1A|fuel-gauge driver
Thermal|CONFIG_THERMAL_QPNP_ADC_TM|thermal zones and throttling
Storage|CONFIG_MMC_SDHCI_MSM|eMMC and SD card controller
USB gadget|CONFIG_USB_CONFIGFS_F_FS|usb-moded functionfs (MTP/ADB)
USB host|CONFIG_USB_MSM_OTG|OTG host mode
Suspend|CONFIG_PM_SLEEP|device suspend/resume
zram|CONFIG_ZRAM|compressed swap for 3 GB of RAM
'
        while IFS='|' read -r sub opt why; do
            [ -n "$opt" ] || continue
            if grep -qxF "${opt}=y" "$TMPCFG"; then
                pass "$sub: $opt"
            else
                fail "$sub: $opt is not built in ($why)"
            fi
        done <<<"$BUILT"

        # Audio machine driver: this tree builds WCD9335/QDSP6 from techpack/audio, whose
        # CONFIG_* values come from techpack/audio/config/sdm450auto.conf (selected by
        # CONFIG_ARCH_MSM8953) and never appear in .config. `# CONFIG_SND_SOC_QCOM is not
        # set` in .config is therefore expected, not an audio defect; the boot-image
        # section checks the driver strings in the built kernel instead.
        note "audio machine driver comes from techpack/audio auto.conf, not .config"

        # Every driver must be built in: the device tarball ships no .ko files, so an
        # option that is =m is a driver that silently does not exist on the phone.
        MODS="$(grep -c '=m$' "$TMPCFG")"
        if [ "$MODS" -ne 0 ]; then
            warn "$MODS option(s) are =m but this port ships no kernel modules; those drivers will be absent"
        else
            pass "no =m options: the built-in-only invariant holds"
        fi
    fi
    rm -f "$TMPCFG"
fi

# =============================================================== 5. device tarball
if [ -n "$DEVICE_TAR" ]; then
    echo "-- device tarball ($DEVICE_TAR)"
    if [ ! -s "$DEVICE_TAR" ]; then
        fail "$DEVICE_TAR is missing or empty"
    else
        LIST="$(tar -tJf "$DEVICE_TAR" 2>/dev/null)"
        if [ -z "$LIST" ]; then
            fail "$DEVICE_TAR is not a readable .tar.xz"
        else
            KOS="$(printf '%s\n' "$LIST" | grep -c '\.ko$')"
            if [ "$KOS" -eq 0 ]; then
                note "no .ko files in the tarball: correct only while every driver is =y"
            else
                pass "$KOS kernel module(s) shipped under /opt/halium-overlay/lib/modules"
            fi
            has "$LIST" "system/opt/halium-overlay/lib/modules/" \
                && pass "overlay store modules path present" \
                || fail "overlay store modules path missing from the device tarball"
            has "$LIST" "partitions/boot.img" \
                && pass "boot image included at partitions/boot.img" \
                || warn "no partitions/boot.img in the device tarball"
        fi
    fi
fi

# =============================================================== 6. boot image / DTB
if [ -n "$BOOT" ]; then
    echo "-- boot image ($BOOT)"
    if [ ! -s "$BOOT" ]; then
        fail "$BOOT is missing"
    else
        python3 - "$BOOT" > /tmp/.sakura-dtb-strings.$$ 2>/dev/null <<'PY' || fail "could not read DTBs out of $BOOT"
import struct, sys, zlib
data = open(sys.argv[1], 'rb').read()
if data[:8] != b'ANDROID!':
    sys.exit(1)
ksize = struct.unpack('<I', data[8:12])[0]
kern = data[2048:2048 + ksize]
obj = zlib.decompressobj(16 + zlib.MAX_WBITS)
decompressed = obj.decompress(kern)
blob = decompressed + obj.unused_data
import re
strings = re.findall(rb'[ -~]{5,}', blob)
out = []
for s in strings:
    t = s.decode('ascii', 'replace')
    if any(k in t for k in ('focaltech', 'synaptics', 'goodix', 'fpc,', 'imx486',
                            'ov12a10', 'ov5675', 's5k5e8', 'mdss_dsi', 'wcnss',
                            'tasha', 'smb', 'qcom,mdss-dsi-panel-name', 'wcd9335',
                            'q6asm', 'msm_pcm')):
        out.append(t)
print('\n'.join(sorted(set(out))))
PY
        DTBSTR="$(cat /tmp/.sakura-dtb-strings.$$ 2>/dev/null)"
        rm -f /tmp/.sakura-dtb-strings.$$
        if [ -z "$DTBSTR" ]; then
            warn "no device-tree strings matched; cannot confirm the panel/touch/camera nodes"
        else
            has "$DTBSTR" "focaltech,5446" \
                && pass "DTB: FocalTech FT5446 touchscreen node" \
                || warn "DTB has no focaltech,5446 node (a different panel variant?)"
            has "$DTBSTR" "synaptics" \
                && note "DTB also carries a Synaptics DSX touchscreen node (panel variants)"
            if has "$DTBSTR" "imx486" || has "$DTBSTR" "ov12a10"; then
                pass "DTB: main camera sensors (imx486 / ov12a10)"
            else
                warn "no known main-camera sensor node in the DTB"
            fi
            if has "$DTBSTR" "ov5675" || has "$DTBSTR" "s5k5e8"; then
                pass "DTB: front camera sensors (ov5675 / s5k5e8)"
            else
                warn "no known front-camera sensor node in the DTB"
            fi
            has "$DTBSTR" "tasha" \
                && pass "DTB: WCD9335 (tasha) audio codec" \
                || warn "no tasha audio codec node in the DTB"
            # The audio machine driver is built from techpack/audio, so it is invisible in
            # .config; the compiled kernel's own strings are the evidence.
            if has "$DTBSTR" "wcd9335" && has "$DTBSTR" "q6asm"; then
                pass "audio: WCD9335 codec and QDSP6 front-end compiled into the kernel"
            else
                fail "audio: WCD9335/QDSP6 drivers are not in the built kernel (techpack/audio not built)"
            fi
        fi

        # Kernel cmdline carried by the port (deviceinfo) must point firmware loading at the
        # vendor firmware partition, otherwise KGSL/Wi-Fi/BT firmware never loads.
        CMDLINE="$(grep -E '^deviceinfo_kernel_cmdline=' "$ROOT/deviceinfo" | cut -d'"' -f2)"
        has "$CMDLINE" "firmware_class.path=/vendor/firmware_mnt/image" \
            && pass "cmdline sets firmware_class.path to the vendor firmware partition" \
            || fail "cmdline lost firmware_class.path: vendor firmware (GPU/Wi-Fi/BT) will not load"
        has "$CMDLINE" "androidboot.selinux=permissive" \
            && warn "cmdline still boots SELinux permissive (bring-up only, do not ship)"

        # ---- 6b. the config embedded in the packaged boot image itself.
        # `autoconf.h` says what the build directory compiled; this says what a phone
        # would actually run. v0.1.5 shipped a boot image built from the right tree but
        # carrying another ramdisk, so the artifact has to be read, not assumed.
        echo "   kernel config inside $BOOT"
        BOOTCFG="$(mktemp)"
        if python3 - "$BOOT" "$BOOTCFG" <<'PY'
import struct, sys, zlib
data = open(sys.argv[1], 'rb').read()
if data[:8] != b'ANDROID!':
    sys.exit(1)
ksize = struct.unpack('<I', data[8:12])[0]
obj = zlib.decompressobj(16 + zlib.MAX_WBITS)
kernel = obj.decompress(data[2048:2048 + ksize])
i = kernel.find(b'IKCFG_ST')
if i < 0:
    sys.exit(1)
j = kernel.find(b'IKCFG_ED', i)
open(sys.argv[2], 'wb').write(zlib.decompress(kernel[i + 8:j], 16 + zlib.MAX_WBITS))
PY
        then
            # subsystem|option
            PACKED='
Bluetooth core|CONFIG_BT
Bluetooth BR/EDR|CONFIG_BT_BREDR
Bluetooth transport (/dev/vhci)|CONFIG_BT_HCIVHCI
Bluetooth LE|CONFIG_BT_LE
Bluetooth RFCOMM|CONFIG_BT_RFCOMM
Bluetooth PAN/BNEP|CONFIG_BT_BNEP
Bluetooth HID|CONFIG_BT_HIDP
Console hand-off|CONFIG_VT
Console hand-off|CONFIG_VT_CONSOLE
Console hand-off|CONFIG_FRAMEBUFFER_CONSOLE
devtmpfs|CONFIG_DEVTMPFS
devtmpfs|CONFIG_DEVTMPFS_MOUNT
overlayfs|CONFIG_OVERLAY_FS
user namespaces|CONFIG_USER_NS
Android binder|CONFIG_ANDROID_BINDER_IPC
GPU (KGSL)|CONFIG_QCOM_KGSL
GPU memory (ION)|CONFIG_ION_MSM
display (MDSS framebuffer)|CONFIG_FB_MSM_MDSS
zram|CONFIG_ZRAM
'
            while IFS='|' read -r sub opt; do
                [ -n "$opt" ] || continue
                if grep -qxF "${opt}=y" "$BOOTCFG"; then
                    pass "packaged boot image: $sub ($opt)"
                else
                    fail "packaged boot image lacks ${opt}=y ($sub)"
                fi
            done <<<"$PACKED"
        else
            fail "could not read an embedded config out of $BOOT: the packaged kernel's options are unproven"
        fi
        rm -f "$BOOTCFG"
    fi
fi

echo
cat <<'EOF'
Level C is NOT covered here: Wi-Fi association, calls/SMS, camera capture, GPS fix,
sensors, suspend/resume and battery drain all need a physical sakura. Use
docs/DEVICE_TEST_CHECKLIST.md. Nothing in this output proves acceleration or any other
hardware function works on the phone.
EOF

if [ "$FAIL" -ne 0 ]; then
    echo "verify-device-hardware: $FAIL problem(s), $WARN warning(s)"
    exit 1
fi
echo "verify-device-hardware: source-level checks passed ($WARN warning(s))"
exit 0
