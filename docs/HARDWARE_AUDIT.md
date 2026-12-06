# Full-device hardware audit — Redmi 6 Pro (`sakura`), Halium 9, Ubuntu Touch 24.04

**Status: source-level audit complete. Nothing here is a hardware result. No Redmi 6 Pro
was available, so no component below is marked *working*.** The phone has not booted this
port yet; the table is therefore a verified inventory of the pieces the port ships, plus
the defects that were found in them and fixed.

Companion documents:

* [docs/GPU_AUDIT.md](GPU_AUDIT.md) — the graphics stack in depth (KGSL/ION/MDSS/libhybris).
* [docs/DEVICE_TEST_CHECKLIST.md](DEVICE_TEST_CHECKLIST.md) — the Level C tests that need
  the phone, with exact commands and pass criteria.
* `scripts/verify-device-hardware.sh` — the automated half of this audit, run in CI.

Status vocabulary (used strictly):

| Status | Meaning |
| --- | --- |
| **WORKING** | Verified on a physical sakura. **Nothing has this status yet.** |
| **CONFIGURED** | Kernel driver, device-tree node, userspace packages/services and permissions are all present and consistent *in the artifacts*; hardware not verified. |
| **PARTIALLY WORKING** | A reproduced problem in one part of the chain. |
| **BROKEN** | A specific defect reproduced at source level that stops the component working. |
| **MISSING** | A required piece is absent from the port. |
| **UNKNOWN** | Not enough evidence either way. |

Evidence base: `build-in/boot.img` (kernel config extracted from the embedded IKCONFIG,
DTBs extracted from the appended blob), `build-in/rootfs.img` (read with `debugfs`, no
mount), `build-in/device_sakura.tar.xz`, the kernel tree at
`mahajant99/kernel_xiaomi_msm8953@lineage-17.1` (driver sources), and the rootfs DPKG
database.

---

## 1. Architecture in one paragraph

This is a Halium 9 port: an unmodified Ubuntu Touch arm64 rootfs runs on top of the
phone's **Android 9 vendor partition**, with `libhybris` translating HAL calls. The kernel
is the vendor 4.9 tree (`4.9.233-Kerminator`) with **every driver built in** — the device
tarball ships no `.ko` files at all (`modules.dep` is empty, `modules.builtin` lists 636
entries), so any `=m` option is a driver that does not exist on the phone. Userspace is the
stock Ubuntu Touch set: Lomiri/Mir, NetworkManager + wpa_supplicant, oFono (+ RIL binder
plugin), BlueZ + BlueBinder, PulseAudio + `module-droid`, sensorfw, repowerd, usb-moded,
udisks2. The device-specific part of the rootfs is **only** `device/overlay` (DeviceInfo
YAML, udev rules, one systemd drop-in).

---

## 2. Audit matrix

| # | Component | Status | Evidence | Note |
| --- | --- | --- | --- | --- |
| 1 | Boot chain, init, Halium container | CONFIGURED | `CONFIG_DEVTMPFS(_MOUNT)`, `OVERLAY_FS`, `NAMESPACES`, `USER_NS`, `CGROUPS`, `MEMCG`, `VETH`, `ANDROID_BINDER_IPC` all `=y`; boot ramdisk verified by `verify-bootimg.py` (350 cpio entries, pstore hook, 2 DTBs); `lxc-android-config.service` + `mount-android-partitions` + `pre-start.sh` present; `/vendor -> android/vendor`; `/opt/halium-overlay` integrated | never booted; SELinux is still `permissive` (see §4) |
| 2 | Display / panel | CONFIGURED | `CONFIG_FB_MSM_MDSS=y` (+ `_COMMON`, `_WRITEBACK`), no `CONFIG_DRM`; DTB carries the panel nodes and `qcom,mdss-dsi-panel-name`; Mir `graphics-android2` present | panel variant chosen by `qcom,board-id` at boot; brightness through `qcom,mdss-dsi-bl-pmic-control-type`/WLED |
| 3 | Touchscreen | CONFIGURED (was BROKEN by config) | `CONFIG_TOUCHSCREEN_FT5446=y`, `CONFIG_TOUCHSCREEN_SYNAPTICS_DSX_v26=y`, `CONFIG_TOUCHSCREEN_CYPRESS_CYTTSP5=y`; DTB: `focaltech,5446`, `synaptics,dsx-i2c`; **udev no longer reassigns `/dev/input/event*` to the empty `input` group** | see §3 defect #2 |
| 4 | GPU / rendering | CONFIGURED | `CONFIG_QCOM_KGSL=y`, `CONFIG_ION_MSM=y`, `CONFIG_FB_MSM_MDSS=y`, no DRM; `/dev/kgsl-3d0` + `/dev/ion` rules; libhybris EGL/GLES/gralloc; Mir `graphics-android2`; llvmpipe fallback present | acceleration unverified — see [GPU_AUDIT.md](GPU_AUDIT.md) |
| 5 | CPU / frequency / thermal | CONFIGURED, 1 known risk | `CONFIG_CPU_FREQ=y`, `SCHEDUTIL`/`POWERSAVE`/`PERFORMANCE` governors, `CPU_IDLE`, `THERMAL`, `THERMAL_TSENS`, `THERMAL_QPNP_ADC_TM` | `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y` (Android defconfig choice) and `lpm_levels.sleep_disabled=1` in the cmdline can cost idle power; **left unchanged** because neither can be justified without measurements (§4) |
| 6 | RAM / zram | CONFIGURED (was BROKEN) | `CONFIG_ZRAM=y`, `CONFIG_ZSMALLOC=y`, `zram-touch.service` enabled | the stock unit's `Requisite=android-lxc-config.service` names a unit that does not exist, so zram never started on 3 GB of RAM — fixed with a device-overlay drop-in (§3 defect #3) |
| 7 | Storage, SD card, USB storage | CONFIGURED | `CONFIG_MMC`, `CONFIG_MMC_SDHCI_MSM`, `EXT4_FS(+SECURITY/ACL)`, `F2FS_FS`, `EXFAT_FS`, `VFAT_FS`, `FUSE_FS`, `USB_STORAGE`; `udisks2`; installer requires an already-ext4, unencrypted `/data` | no automatic formatting (by design) |
| 8 | USB, OTG, gadget | CONFIGURED | `USB_GADGET`, `USB_CONFIGFS(_F_FS/_F_MTP/_F_RNDIS…)`, `USB_DWC3_DUAL_ROLE`, `USB_MSM_OTG`, `USB_XHCI/HCD` for host mode; `usb-moded` + `usb-moded-ubports-config` | OTG host mode is a separate claim from the installer's OTG *source detection* |
| 9 | Wi-Fi | CONFIGURED *(firmware on the phone)* | `CONFIG_PRONTO_WLAN=y` (prima/pronto driver for the integrated WCNSS), `CONFIG_CFG80211=y`, `CONFIG_RFKILL=y`; `NetworkManager`, `wpa_supplicant` enabled; `wlan*` udev rule | firmware (`WCNSS_qcom_wlan_nv.bin`, `WCNSS_qcom_cfg.ini`) lives on `/vendor/firmware_mnt`, reached through `firmware_class.path` in the cmdline — only the phone can confirm it loads |
| 10 | Bluetooth | **BROKEN at kernel level — fixed, needs a kernel rebuild** | `# CONFIG_BT_HCIVHCI is not set`, `# CONFIG_BT_LE is not set` and `# CONFIG_BT_BREDR is not set` in `sakura_defconfig`; `bluebinder.service` is enabled and needs `/dev/vhci`; `# CONFIG_BT_HCIUART is not set` too | no transport and no profile stack: Android HAL→`/dev/vhci` (BlueBinder) plus LE and the BR/EDR profiles, which Kconfig silently drops without `BT_BREDR`. All pinned in `device/halium.config` and asserted in the packaged `boot.img`; on the device check `ls -l /dev/vhci` and `hciconfig` |
| 11 | Telephony, SMS, mobile data | CONFIGURED | `ofono.service` enabled, `ofono-binder-plugin`, `ofono-binder-plugin-ext-qti`, `libgrilio-binder1`; `/etc/ofono/ril_subscription.conf` has `[ril_0] socket=/dev/socket/rild`; `rmnet*`/`smd*` udev rules; `CONFIG_USB_CONFIGFS_RMNET_BAM` for the data path | RIL talks to the vendor HAL inside the container; no call/SMS test possible here |
| 12 | Audio (speaker, earpiece, mic, jack) | CONFIGURED | `CONFIG_SND_SOC`, `CONFIG_SLIMBUS_MSM_NGD`, `CONFIG_SND_SOC_WCD9335`/`QDSP6` built from `techpack/audio` (present in the compiled kernel: `wcd9335`, `q6asm`, `msm_pcm` strings); DTB `msm8953-tasha-snd-card`, `qcom,tasha-slim-pgd`; `pulseaudio` + `pulseaudio-modules-droid-*` + `module-droid-discover` in `touch.pa`; `audio` group has `phablet` | routing/mixer values come from the Android HAL and were not touched |
| 13 | Camera | CONFIGURED *(userland unverified)* | `CONFIG_MSM_CAMERA`, `CONFIG_MSM_ISPIF`; DTB sensor nodes for all SKUs: `sakura_imx486_ofilm`, `sakura_ov12a10_sunny`, `sakura_ov5675_{ofilm,qtech}`, `sakura_s5k5e8_{ofilm,sunny}`; `cameraplugin-aal`; `video4linux`/`media` udev rules | the AAL plugin is notoriously partial on Halium; report the exact failure from `lomiri-camera-app` logs rather than assuming |
| 14 | Sensors (accel, prox, light, compass), rotation | CONFIGURED | `CONFIG_SENSORS_SSC=y` → `/dev/sensors`; `CONFIG_IIO`; `sensorfwd.service` enabled (graphical target), `sensorfw-qt5`, `libsensorfw-qt5-hidl`; `plugdev` contains `phablet`; `sakura.yaml` enables all four orientations | sensor *values* need the phone |
| 15 | GPS / location | CONFIGURED | `lomiri-location-service.service` enabled, `lomiri-location-service-bin`, `libgps30t64`; Android GNSS HAL through the container; `lxc.net.0.type = none` + `lxc.namespace.keep = net` keeps AGPS traffic working | network location is not GPS; only a satellite fix counts |
| 16 | Fingerprint | **MISSING** (userspace) | kernel: `CONFIG_FINGERPRINT_FPC1020=y` (platform driver, **sysfs only, no device node**) and `CONFIG_FINGERPRINT_GOODIX_GF3208=y` (creates `/dev/goodix_fp`, class `goodix_fp`); rootfs has only `qml-module-lomiri-settings-fingerprint` — no fingerprint daemon | the old `SUBSYSTEM=="fpc1020"` udev rule could never match and is replaced by a real `goodix_fp` rule; the missing piece is an Ubuntu Touch fingerprint service, which is a porting project of its own |
| 17 | Haptics, buttons | CONFIGURED | `CONFIG_LEDS_QPNP_VIBRATOR_LDO`, `CONFIG_LEDS_QPNP_HAPTICS`, `CONFIG_INPUT_QPNP_POWER_ON`; `timed_output`/`leds` udev rules; repowerd owns the power key | key mapping is Android-side (`/vendor/usr/keylayout`) |
| 18 | Battery, charging | CONFIGURED | `CONFIG_QPNP_SMB5`, `CONFIG_QPNP_FG_D1A`, `CONFIG_QPNP_QG`, `CONFIG_POWER_SUPPLY`; `upower.service`; repowerd; `udev` gives `phablet` access through `plugdev`/`uaccess` | no drain/charge-current measurements — see §4 |
| 19 | Suspend / resume | UNKNOWN | `CONFIG_PM_SLEEP=y`, `CONFIG_SUSPEND=y`, `CONFIG_CPU_IDLE`; `repowerd`; `lpm_levels.sleep_disabled=1` in the cmdline **disables the deep low-power modes** | the single most important thing to measure on the phone; the flag is deliberately left as-is (§4) |
| 20 | Video / multimedia | CONFIGURED *(decode unverified)* | `gst-hybris`, `media-hub`, `qtubuntu-media`, GStreamer base/good/bad; `CONFIG_MSM_VIDC_3X_V4L2=y` | hardware decode is a **separate** path from GPU rendering and is not proven by any of this |
| 21 | Recovery installer | WORKING (mock-tested) | 98/98 mock checks; untouched by this audit | specifically kept separate from the hardware work |

---

## 3. Defects found and fixed

### Defect 1 — the port shipped a kernel with no Bluetooth transport

`device/halium.config` (and therefore the built kernel) had

```
# CONFIG_BT_HCIVHCI is not set
# CONFIG_BT_LE is not set
```

while the rootfs enables `bluebinder.service`, whose whole job is to proxy the Android
Bluetooth HAL to BlueZ **through `/dev/vhci`**, which only exists with
`CONFIG_BT_HCIVHCI`. Cause: `sakura_defconfig` is an Android defconfig; Android's own
Bluetooth stack talks to the chip from userspace (`hci_qca`/vendor services) and never needs
the kernel VHCI driver, so the option is simply not enabled there. A Halium port needs it.

Fix: pin `CONFIG_BT_HCIVHCI=y` plus the host-side profiles BlueZ needs on that link
(`BT_LE`, `BT_RFCOMM`, `BT_RFCOMM_TTY`, `BT_BNEP`, `BT_HIDP`) in `device/halium.config`,
and assert them in `scripts/verify-kernel-config.sh` and
`scripts/verify-device-hardware.sh`. No vendor blob, Android base or architecture changed.

There was a second, quieter half to this defect. `BT_RFCOMM` and `BT_BNEP`
`depends on BT_BREDR`, and `BT_HIDP` on `BT_BREDR && INPUT`, while `sakura_defconfig` sets
`# CONFIG_BT_BREDR is not set` (Android never needs Classic Bluetooth in the kernel). The
fragment therefore looked correct and the first CI build of this fix still shipped a
kernel **without** those three profiles: Kconfig dropped them during `make` with no
error. The build only caught it because
`scripts/verify-device-hardware.sh` extracts the config out of the finished `boot.img`
instead of trusting the fragment or `autoconf.h`. `CONFIG_BT_BREDR=y` is now pinned too, so
all five profile options are asserted in the merged config and in the packaged image.

**This fix is in the source tree only.** The kernel has to be rebuilt for it to exist on a
phone; see §5.

### Defect 2 — the udev rules took the touchscreen away from `phablet`

`70-sakura.rules` contained

```
SUBSYSTEM=="input", KERNEL=="event*", MODE="0660", GROUP="input"
```

Ubuntu Touch's own `65-android.rules` already assigns those nodes to `android_input`, and
`phablet` is a member of `android_input`. udev applies the **last** matching assignment, so
this file silently moved `/dev/input/event*` to `input` — a group that exists in the rootfs
with **no members at all** (`input:x:121:`). The input nodes are not `uaccess`-tagged
either (`70-uaccess.rules` only tags joysticks), so group membership is the access path.

Fix: keep `android_input` for `event*`/`input*`, and use `android_input`/`video`/`audio`/
`plugdev`/`radio`/`android_net` — every one of which exists **and** contains `phablet`.
The checker now fails on any rule that names an empty group, so this class of regression
cannot come back silently.

### Defect 3 — zram never started (stock rootfs, repaired by overlay)

`/lib/systemd/system/zram-touch.service` in the 24.04 rootfs declares

```
Requisite=android-lxc-config.service
After=android-lxc-config.service
```

but no `android-lxc-config.service` exists in the image — the container unit is
`lxc-android-config.service`. A `Requisite=` on a unit that cannot be loaded fails the
whole start job, so compressed swap was never enabled on a 3 GB phone.

Fix: `device/overlay/system/etc/systemd/system/zram-touch.service.d/override.conf` resets
the two lists and names the unit that exists. The unit's own `ExecStart`/size/algorithm are
untouched.

### Defect 4 — a dead fingerprint rule (no functional impact yet)

`SUBSYSTEM=="fpc1020"` never matched anything: `fpc1020_platform_tee.c` is a platform
driver that only exports sysfs attributes. Replaced with rules for the device the Goodix
driver really creates (`/dev/goodix_fp`, class `goodix_fp`). Fingerprint itself remains
MISSING because Ubuntu Touch ships no fingerprint daemon (§2 row 16).

---

## 4. Deliberately **not** changed

| Tempting change | Why it was rejected |
| --- | --- |
| Switch to DRM/freedreno/Turnip | `# CONFIG_DRM is not set` in this vendor tree; there is no KMS path for the panel. It would break display, not accelerate it. |
| Add swap or tweak zram size | zram is already enabled by the stock unit (now that defect 3 is fixed). Adding a swap file/partition on eMMC trades flash wear and latency for RAM without any measurement. |
| `schedutil` as the default governor | `CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE=y` is the Android choice and Android's own init scripts may override it at runtime. Changing it blind can cost responsiveness *or* battery; measure first. |
| Remove `lpm_levels.sleep_disabled=1` | This is the flag that enables the SoC's deep sleep states. Removing it is very likely right for idle drain — but it can also break wake-up sources, and there is no device to test it on. Documented for the first hardware session. |
| Drop `androidboot.selinux=permissive` | Correct long-term, but it needs a policy for the Halium container and every Android service. Shipping enforcing without that policy is an unbootable phone. It stays flagged as a warning in the audit output. |
| Prune "unnecessary" Android services | Several of them (netd, rild, the sensor/audio/camera HALs) *are* the hardware access path. They are not removable without replacing the architecture. |
| Rewrite audio calibration / mixer values | The WCD9335 routing comes from the vendor HAL; guessing values damages call audio. |

---

## 5. What the artifacts contain now, and what still needs a rebuild

`scripts/verify-device-hardware.sh` reads the finished artifacts, not only the sources: it
extracts the kernel config from the packaged `boot.img` itself, compares the installed
`70-sakura.rules` and the zram drop-in inside the generated `rootfs.img` against the audited
sources, resolves every enable symlink in the image, and (in CI, after `build-zip.sh`) checks
that the assembled zip carries those exact bytes. `autoconf.h` alone is never treated as
proof of what the phone would run.

Against the artifacts in this workspace it reports **7 problems, 1 warning**, and all seven
are the one defect: the kernel in `build-in/boot.img` predates defect 1's fix, so
`CONFIG_BT_HCIVHCI`, `CONFIG_BT_LE`, `CONFIG_BT_RFCOMM`, `CONFIG_BT_BNEP` and
`CONFIG_BT_HIDP` are missing from both the extracted config and the boot image's embedded
copy. The warning is the known bring-up limitation in §4. As the positive control for the
new check, the same run against a synthetic boot image whose embedded config carries the
fragment reports 0 problems; against the shipped boot image it fails exactly those five
options.

The **kernel** in `build-in/boot.img` predates defect 1's fix, and this environment cannot
build a 4.9 ARM kernel (no toolchain, no root). Therefore:

* the udev/zram fixes are **in the rootfs** and reachable by a zip built from this tree —
  verified by patching `build-in/rootfs.img` with the overlay, recompressing it and
  rebuilding the zip: the `images/rootfs.img.gz` inside the new zip is byte-identical
  (sha256 `c5939dbc…`) to the image whose `/usr/lib/udev/rules.d/70-sakura.rules` and
  `zram-touch.service.d/override.conf` were read back with `debugfs`;
* **Bluetooth needs the next CI build**, which merges `device/halium.config` into the
  kernel config. The audit will then extract the config from the new `boot.img` and report
  the five Bluetooth options as ok; the build fails if it cannot. Until that build exists,
  Bluetooth on the phone is still dead.

---

## 6. What still needs a physical device

Everything in [DEVICE_TEST_CHECKLIST.md](DEVICE_TEST_CHECKLIST.md). The short list of
claims this document does **not** make: that the phone boots, that the panel lights up,
that touch works, that the GPU is used (rather than llvmpipe), that Wi-Fi associates, that
a SIM is detected, that calls or SMS work, that Bluetooth or BLE works, that audio plays,
that the camera captures, that GPS fixes, that sensors report, that suspend/resume works,
or anything about battery life. No benchmark numbers are given because none were measured.
