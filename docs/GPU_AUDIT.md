# GPU and graphics-stack audit — sakura (Redmi 6 Pro), Halium 9, Ubuntu Touch 24.04

**Status: source-level audit complete; hardware acceleration NOT verified.**

> Follow-up: the whole-device audit ([docs/HARDWARE_AUDIT.md](HARDWARE_AUDIT.md)) found that
> the same udev file was also reassigning `/dev/input/event*` to an empty group, and that the
> kernel lacked the VHCI driver BlueBinder needs. Both are fixed there; this document is kept
> as the graphics-specific record.

Nothing in this document claims that GPU acceleration works on a real phone. No Redmi 6 Pro
was available, so every statement below is either (a) read out of the artifacts this repo
builds, or (b) read out of the kernel/vendor source the port is built on. The section
["What still needs a physical device"](#what-still-needs-a-physical-device) lists the exact
commands that turn this audit into a hardware result.

Hardware used for the audit: the locally built `boot.img`, `rootfs.img` and
`android-rootfs.img` from commit `799bdf8` (payloads identical to `4f2a8af`).

---

## 1. Graphics architecture

This port does **not** use DRM/KMS and does **not** use a mainline GPU driver. It is the
Android graphics stack, bridged into Linux userspace by libhybris:

```
Lomiri (Qt/QML, GLES scene graph)
  └── Mir 2.x server, platform plugin: graphics-android2
        └── libhybris: libEGL_libhybris.so.0 / libGLESv2_libhybris.so.2
              └── Android vendor HALs from the phone's Android 9 vendor partition
                    ├── libGLESv2 / Adreno 506 userspace driver (vendor, closed)
                    ├── gralloc.msm8953  → /dev/ion   (ION buffers)
                    └── hwcomposer.msm8953 → /dev/kgsl-3d0 (KGSL submission)
                          └── kernel: CONFIG_QCOM_KGSL, CONFIG_ION_MSM,
                                      CONFIG_FB_MSM_MDSS  (panel via MDSS/framebuffer)
```

Key consequence: **there is no `/dev/dri/card0` and no DRM render node on this device.**
The kernel is built with `# CONFIG_DRM is not set` (verified in the config embedded in the
shipped `boot.img`), so Mesa's `freedreno`/`msm` and `turnip` backends cannot be used here,
and installing them would not enable acceleration.

## 2. Actual GPU driver used

| Layer | Component | Verified how |
| --- | --- | --- |
| GPU kernel driver | Qualcomm **KGSL** (`CONFIG_QCOM_KGSL=y`, `CONFIG_QCOM_KGSL_IOMMU=y`) | config extracted from the shipped `boot.img` |
| GPU device node | `/dev/kgsl-3d0`, udev class **`kgsl`** | `drivers/gpu/msm/kgsl.c` at the pinned kernel commit (`class_create(THIS_MODULE, "kgsl")`) |
| Buffer allocator | **ION** (`CONFIG_ION=y`, `CONFIG_ION_MSM=y`), `/dev/ion` | kernel config + `drivers/staging/android/ion` |
| Display controller | **MDSS framebuffer** (`CONFIG_FB_MSM_MDSS=y`) | kernel config |
| GPU userspace | Adreno 506 driver from the **Android 9 vendor partition** — *not shipped by this repo* | GSI has no `/vendor/lib64/egl`; blobs come from the phone |
| Compositor backend | Mir **`graphics-android2`** | `rootfs.img:/usr/lib/aarch64-linux-gnu/mir1/server-platform/` |

The Adreno 506 firmware is loaded by the vendor driver from
`/vendor/firmware_mnt/image` (`firmware_class.path` is set in the kernel cmdline for exactly
this reason). The firmware is part of the phone's firmware partition, not of this zip.

## 3. EGL / OpenGL ES status

Present and correctly selected in `rootfs.img`:

* `libhybris`: `libEGL_libhybris.so.0.0.0`, `libGLESv2_libhybris.so.2.0.0`,
  `libGLESv1_CM_libhybris.so.1.0.1`, `libgralloc.so.1.0.0`,
  `libhybris-hwcomposerwindow.so.1.0.0`, `libhybris-common.so.1.0.0`.
* EGL vendor selection (`glvnd`): `10_libhybris.json` → `libEGL_libhybris.so.0`, and
  `50_mesa.json` → `libEGL_mesa.so.0`. glvnd loads these in lexical order, so **libhybris
  wins and Mesa is the fallback**, which is the intended order.
* Mir client platform `android2.so.5` and server platform `graphics-android2.so.16` are
  both installed, so clients and the compositor agree on the backend.

This is a *packaging* result. Whether `eglInitialize()` succeeds against the Adreno 506
driver is not knowable without the phone.

## 4. Hardware vs software rendering

| Capability | Status |
| --- | --- |
| GPU kernel path (KGSL/ION) | **present** in the shipped kernel |
| GPU userspace path (libhybris + vendor HAL) | **present in rootfs**; vendor HAL depends on the phone's Android 9 vendor partition |
| Compositor GPU backend (`graphics-android2`) | **present** |
| Hardware acceleration explicitly disabled? | **no** — no `deviceinfo_lomiri_disable_hardware_acceleration`, and `sakura.yaml` does not disable it |
| Software fallback available? | **yes** — Mesa `swrast_dri.so` (llvmpipe) is in the rootfs |
| **Acceleration actually working** | **NOT VERIFIED — needs the device** |

The software fallback matters: if EGL fails to initialise against the vendor driver, Qt's
scene graph falls back to llvmpipe. That path *looks* like a working UI, which is precisely
why "the screen lights up" is not evidence of acceleration. On this port the distinction has
to be made by reading the renderer string (section 7).

## 5. Hardware video decoding — separate capability

Hardware video decode is **not** part of GPU rendering and is not enabled by any of the GPU
options above. The kernel exposes the V4L2 venus/vidc path
(`CONFIG_MSM_VIDC_3X_V4L2=y`), and the rootfs ships `libgstv4l2codecs.so`, but the Android
`OMX`/`c2` media HAL that the Adreno 506 devices actually use lives on the vendor partition
and is not exercised by this audit. Treat hardware video decode as **unverified and
independent** of compositing.

## 6. The defect found and fixed

**`device/overlay/system/usr/lib/udev/rules.d/70-sakura.rules` could never grant GPU access.**

The old file had:

```udev
KERNEL=="kgsl-3d0", MODE="0660", GROUP="graphics"
SUBSYSTEM=="graphics", KERNEL=="kgsl*", MODE="0660", GROUP="graphics"
```

Two independent bugs, both verified against the actual kernel source and the actual
shipped rootfs:

1. **Wrong subsystem.** `drivers/gpu/msm/kgsl.c` registers its device class as `"kgsl"`
   (`kgsl_driver.class = class_create(THIS_MODULE, "kgsl")`), so the node's `SUBSYSTEM` is
   `kgsl`, never `graphics`. The `SUBSYSTEM=="graphics", KERNEL=="kgsl*"` rule is dead.
   The `KERNEL=="kgsl-3d0"` rule does match — but then bug 2 applies.
2. **Nonexistent group.** The Ubuntu Touch rootfs has **no `graphics` group**. Its
   `/etc/group` defines `android_graphics:x:1003:phablet`, `render:x:125:` (empty),
   `video:x:44:phablet`. `GROUP="graphics"` therefore leaves `/dev/kgsl-3d0` as
   `root:root 0660`, so `phablet` (which runs Lomiri/Mir) cannot open the GPU at all and
   every GL client falls back to software rendering.

Note that Halium's own guidance is that these rules are generated from the Android
`ueventd.rc`. The GSI's `ueventd.rc` only sets `/dev/kgsl 0666 root root` and
`/dev/graphics/* 0660 root graphics` — it never mentions `/dev/kgsl-3d0`, and it uses the
same `graphics` group this rootfs does not have. So the generated-rule path does not cover
the 3D node either.

**Fix (smallest compatible change, `70-sakura.rules` only):**

```udev
KERNEL=="kgsl-3d0", GROUP="android_graphics", MODE="0660"
KERNEL=="kgsl-2d*", GROUP="android_graphics", MODE="0660"
KERNEL=="kgsl",     GROUP="android_graphics", MODE="0660"
KERNEL=="ion",      GROUP="android_graphics", MODE="0660"
```

* matches the real class/name, so the rule fires;
* uses `android_graphics`, which **exists** and already contains `phablet`;
* adds `/dev/ion`, without which gralloc buffer allocation stays root-only.

Nothing else changed: no kernel rebuild, no blob replacement, no Mesa version change, no
switch of graphics architecture. The kernel config additions in `device/halium.config`
(`CONFIG_QCOM_KGSL`, `CONFIG_ION*`, `CONFIG_FB_MSM*`) are already set by
`sakura_defconfig` — they are pinned there (and asserted by `scripts/verify-gpu-stack.sh`)
so a future defconfig change cannot silently drop the GPU path.

## 7. What still needs a physical device

Everything below is unverified. Run it on a booted sakura:

```sh
# 1. Did KGSL probe, and is the node there with the right ownership?
dmesg | grep -i -E 'kgsl|adreno|ion|mdss'
ls -l /dev/kgsl-3d0 /dev/ion          # expect root:android_graphics 0660
id phablet                           # expect android_graphics in the group list

# 2. Does EGL initialise against the vendor driver (not llvmpipe)?
eglinfo -B                            # or: eglinfo 2>&1 | head -40
#    Vendor/renderer should name the Adreno/vendor driver, NOT "llvmpipe"/"softpipe".

# 3. Is Lomiri compositing on the GPU?
journalctl -b -u lomiri | grep -i -E 'egl|gl|renderer|platform'
systemctl status lomiri

# 4. Confirm there is no DRM node (expected, not a fault)
ls /dev/dri 2>&1                      # expect "No such file or directory"

# 5. Smoothness is a judgement call: scroll the app grid and a long list.
```

Interpreting the results:

* `eglinfo` says **llvmpipe/softpipe** → EGL fell back; the udev fix did not take effect,
  or the vendor driver failed to load (check `dmesg` for the Adreno firmware load).
* `/dev/kgsl-3d0` still `root:root` → the rule did not apply (udev did not reload, or the
  node appeared before the rule was installed); `udevadm trigger --subsystem-match=kgsl`.
* No `/dev/kgsl-3d0` at all → KGSL did not probe; that is a kernel/DT problem, not a
  userspace one, and is outside this audit.

## 8. Checks actually run (source level)

`scripts/verify-gpu-stack.sh` — new, also wired into CI before the build:

* `device/halium.config` pins KGSL, KGSL IOMMU, ION, ION_MSM, DMA_SHARED_BUFFER,
  SYNC_FILE, FB, FB_MSM, FB_MSM_MDSS; must **not** enable `CONFIG_DRM_MSM`.
* udev rules match `/dev/kgsl-3d0` by kernel name, do not rely on `SUBSYSTEM=="graphics"`
  for kgsl, expose `/dev/ion`, and never reference a nonexistent `graphics` group.
* `rootfs.img`: `graphics-android2` present, libhybris EGL/GLES/gralloc present,
  `10_libhybris.json` selects libhybris before Mesa, `android_graphics` and `video` groups
  exist, `sakura.yaml` does not disable acceleration, `swrast_dri.so` fallback present.
* kernel config (extracted from `boot.img`): KGSL/ION/MDSS/DMA_SHARED_BUFFER set, no DRM.

Result on the shipped artifacts: **all checks pass, 0 warnings** (the only `note`s are that
Mesa is present as the fallback and that `msm_dri.so` is unusable without DRM, both expected).

Negative tests, to prove the checker is not vacuous:

* the *old* broken rules file → 3 `FAIL`s (subsystem, `/dev/ion`, `graphics` group);
* a kernel config with `CONFIG_QCOM_KGSL` unset → `FAIL`;
* the fixed rules file → exit 0.

`scripts/verify-kernel-config.sh` was extended with the same nine GPU options: 37 checks
pass against the config embedded in the shipped `boot.img`.

Installer mock suite re-run unchanged: **98 passed, 0 failed** — the graphics work did not
touch or weaken the recovery installer.

## 9. Limitations

* No physical Redmi 6 Pro: **acceleration is unverified**, and so is every row in section 7.
* The Adreno 506 userspace driver, gralloc and HWC are **not in this repository** and not in
  the zip; they come from the phone's Android 9 vendor partition. If that partition is not
  Android 9 / SDK 28, the graphics stack is not the only thing that breaks.
* `eglinfo`/`dmesg` checks are listed, not executed — this environment has no sakura kernel
  and no Adreno hardware, and running them against a desktop GPU would prove nothing.
* Hardware video decode is out of scope and remains unverified (section 5).
* Smoothness of Lomiri animations cannot be established from artifacts at all.
