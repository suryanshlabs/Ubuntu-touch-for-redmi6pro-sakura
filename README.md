# Ubuntu Touch for Redmi 6 Pro (sakura)

A community Ubuntu Touch 24.04 (Halium 9) port for the **Xiaomi Redmi 6 Pro — codename
`sakura`**, delivered as an **OrangeFox / TWRP flashable zip**.

> **Status: builds and flashes, has not booted yet.** Every release so far installs and then
> stops on the Xiaomi MI logo. v0.1.5 fixes the two defects an audit of the boot chain found,
> and v0.1.6 puts the pstore log capture into the ramdisk that v0.1.5-beta shipped without.
> Both defects independently stop this port before a UI can appear:
>
> 1. **The kernel had no console.** `sakura_defconfig` ships `# CONFIG_VT is not set`, so
>    `console=tty0` was ignored, the panel kept whatever the bootloader drew (the MI logo),
>    and `/dev/console` had no tty driver behind it - the Halium initramfs' final
>    `run-init ... <dev/console` hand-off cannot work in that state. VT and the framebuffer
>    console are now on and the build fails without them.
> 2. **Wrong Halium generation.** The port shipped a Halium 10 / Android 10 (SDK 29) GSI, but
>    sakura's last firmware is Android 9 (SDK 28). Halium 9 is the correct generation; it is
>    what ships now.
>
> The boot image also instantiates the pstore/ramoops region the vendor DTS reserves but
> never used, and the initramfs copies the records to `/data/pstore-logs`, so the next failed
> boot leaves a kernel log that can be read from recovery:
> [docs/BOOT_LOG_COLLECTION.md](docs/BOOT_LOG_COLLECTION.md).
>
> Nothing has been booted on hardware yet, and no release is claimed to boot. See
> [docs/PORTING_LOG.md](docs/PORTING_LOG.md) for the evidence and what is still unverified.

---

## Device

| | |
| --- | --- |
| Name | Xiaomi Redmi 6 Pro (India) / Mi A2 Lite (global, `daisy`) |
| Codename | **sakura** |
| SoC | Qualcomm Snapdragon 625 (MSM8953), 8x Cortex-A53 @ 2.0 GHz, Adreno 506 |
| RAM / storage | 3 GB / 32 GB (a 4 GB variant exists) |
| Display | 5.84" IPS, 1080x2280, ~432 ppi |
| Kernel | Linux 4.9 (msm-4.9), arm64 |
| Partitions | boot, recovery, system (3.0 GiB), vendor, **no super**, A-only |
| Camera | 12 MP IMX486 rear + 5 MP OV5675 front |
| Fingerprint | FPC1020 / Goodix, depending on the device variant |

Full research, sources and decisions: [RESEARCH.md](RESEARCH.md).

## What is targeted

| Piece | Choice | Why |
| --- | --- | --- |
| Halium version | **9.0** (Android 9) | sakura's last firmware (MIUI V12.0.4.0.PDMMIXM) is Android 9 / SDK 28, and Halium's generation follows the vendor partition; the one verified working sakura port is Halium 9 |
| Ubuntu Touch release | **24.04-2.x** (Noble) | current stable series |
| Kernel | 4.9, `mahajant99/kernel_xiaomi_msm8953`, branch `lineage-17.1` | the tree the sakura device trees build against |
| Build method | Standalone kernel (UBports `halium-generic-adaptation-build-tools`) | 20-30 GB and one CI runner; a full Halium tree needs 60-120 GB |
| Install method | **Flashable zip via OrangeFox / TWRP**, single-boot: it replaces the boot image | sakura's 3.0 GiB system partition has no room for a 4 GiB rootfs image plus updates, so the image lives in `/data` |

There is **no dual-boot menu**. The zip overwrites the `boot` partition with the Halium
kernel and initramfs, so the phone boots straight into Ubuntu Touch every time and Android
stops booting (reflash the saved boot backup (`/data/sakura-ut-backup/boot-before-install.img`) to bring it back). Only the rootfs *files*
live in `/data`: `systempart=` is deliberately **not** in the kernel cmdline, the rootfs is
`/data/rootfs.img` and the Android GSI `/data/android-rootfs.img`.

## Build (GitHub Actions)

```bash
git push origin main                        # build only -> workflow artifacts
git tag v0.1.0 && git push origin v0.1.0    # build + GitHub Release
```

`.github/workflows/build.yml` installs the dependencies, runs `./scripts/preflight.sh`
(seconds; validates `deviceinfo`, the download URLs and every script), runs `./build.sh`
(kernel + boot image), downloads the UT rootfs and the Halium 9 GSI, builds `rootfs.img`,
and packages `dist/sakura-ut24.04-halium9-v*.zip` together with its `.sha256` and
`.buildinfo`. If the clang toolchain cannot build the kernel, the workflow retries the
build with the GCC 4.9 prebuilts instead of failing.

Local build, with the exact apt packages and the expected output of each step:
[docs/BUILD_ME.md](docs/BUILD_ME.md).

```bash
./scripts/preflight.sh                  # validate config/URLs/scripts first
./build.sh                              # kernel + boot.img + device tarball
./scripts/fetch-prebuilts.sh            # rootfs (927 MiB) + Halium 9 GSI (~137 MiB)
sudo -E ./scripts/make-rootfs-image.sh  # ext4 rootfs image + device overlay
./scripts/build-zip.sh                  # -> dist/*.zip
```

## Install

Requirements: unlocked bootloader, OrangeFox/TWRP for sakura, **Android 9 firmware** installed
(MIUI V12.0.4.0.PDMMIXM or any ROM with `ro.vendor.build.version.sdk=28`), `/data` formatted
**ext4** (ext2/ext3 and f2fs are rejected) and not encrypted, and ~5,437 MiB free in
`/data` — the exact figure the installer checks, computed from the zip's manifest and
including payload staging, the boot backup, ext4 overhead and a 256 MiB margin. The
installer fails closed when `df` cannot establish the free space.

Before installation, manually in OrangeFox:

1. Boot into OrangeFox and open **Format Data**, then manually confirm it.
2. Reboot OrangeFox back into Recovery.
3. Open **Wipe** and manually wipe **System**, **Cache**, **Dalvik/ART Cache**.

The ZIP never formats, repartitions or wipes `/data`, and the manual Format Data step is
required: the zip assumes `/data` is already formatted and empty.

The same ZIP is used for both flash methods:

* **Method A: USB OTG** — keep the ZIP on a USB pendrive, connect it via USB OTG, then
  in OrangeFox: *Install* → browse to **USB OTG storage** → select the ZIP → swipe to
  flash.
* **Method B: PC ADB Sideload** — keep the same ZIP on a PC, enter OrangeFox's ADB
  Sideload mode, send the package; the recovery receives and executes it.

After flashing, the common installer detects the source (OTG or ADB Sideload) from the
package path and its mount in `/proc/mounts` (fuseblk/exFAT OTG is recognised), and
ADB Sideload is verified against the AOSP/TWRP contract (`update-binary <api>
<status_fd> <package-path>`, with the package served at `/sideload/package.zip`). It
validates the zip against its manifest (entry, destination, mode, size, sha256), mounts
userdata only when it is not already mounted, requires ext4 strictly, installs and
verifies `/data/rootfs.img`, `/data/android-rootfs.img` and
`/data/sakura-ubuntu-touch-build.prop`, preserves any valid existing stock boot
backup (never overwriting it with a Halium image; `.meta` records `backup_kind`),
and only then flashes the Halium boot image last and reads the boot partition back.
Full step-by-step instructions, including rollback:
[docs/INSTALL_ME.md](docs/INSTALL_ME.md).

## Hardware status

No build has reached userspace yet, so **no row is "working"**. What the table records is
whether the port ships the pieces a feature needs; the full evidence per row, the defects
that were found and what still needs the phone are in
[docs/HARDWARE_AUDIT.md](docs/HARDWARE_AUDIT.md).

| Feature | Status |
| --- | --- |
| Boot chain, display, touch | configured at source level; never booted |
| GPU acceleration (Adreno 506 / KGSL) | configured; **acceleration unverified** — [docs/GPU_AUDIT.md](docs/GPU_AUDIT.md) |
| CPU, RAM, zram | configured; stock zram unit's dangling `Requisite` repaired by a device overlay |
| Wi-Fi | configured (prima/pronto built in, firmware comes from the phone's vendor partition) |
| Bluetooth / BLE | was **broken** in the shipped kernel (no `/dev/vhci`, no BLE); fixed in `device/halium.config`, **needs a kernel rebuild** |
| Cellular, SMS, data | configured (oFono + RIL binder plugin + `[ril_0]`) |
| Audio, mic, speaker | configured (WCD9335/QDSP6 + PulseAudio `module-droid`) |
| Camera | configured (Android camera HAL via `cameraplugin-aal`) |
| Fingerprint | **missing**: kernel drivers exist, Ubuntu Touch ships no fingerprint daemon |
| Sensors, GPS, vibration | configured (SSC + sensorfw, location-service, qpnp vibrator) |
| USB / OTG / charging | configured (gadget configfs, dwc3 dual role, usb-moded) |
| Suspend / resume, battery life | unknown — needs the phone; see [docs/DEVICE_TEST_CHECKLIST.md](docs/DEVICE_TEST_CHECKLIST.md) |

Each row gets a real result in [docs/PORTING_LOG.md](docs/PORTING_LOG.md) once the build
has run and someone flashes it and works through the on-device checklist.

## Repository layout

```
.
├── README.md                     this file
├── RESEARCH.md                   specs, Halium choice, sources, sizes, hurdles
├── deviceinfo                    Halium build config (sakura, Halium 9, arm64)
├── build.sh                      wrapper around the UBports build tools
├── .github/workflows/build.yml   CI: build -> zip -> artifacts / GitHub Release
├── .gitlab-ci.yml                UBports shared pipeline (optional)
├── overlay/README.md             port-root overlay required by the upstream tarball script
├── device/
│   ├── halium.config             kernel config fragment (binder, namespaces, cgroups)
│   ├── overlay/system/...        rootfs overlay: deviceinfo YAML, udev rules, zram drop-in
│   └── ramdisk-recovery-overlay/ overlay for a future UBports recovery
├── kernel/README.md              which kernel, why, what is still open
├── docs/GPU_AUDIT.md             graphics stack audit (KGSL/libhybris/Mir), what is unverified
├── docs/HARDWARE_AUDIT.md        whole-device audit: every subsystem, defect, and limit
├── docs/DEVICE_TEST_CHECKLIST.md the tests that need a real sakura, with commands
├── scripts/verify-gpu-stack.sh   source-level GPU audit, run in CI before the build
├── scripts/verify-device-hardware.sh  source-level whole-device audit, run in CI
├── proprietary/README.md         vendor blobs: where they come from, how to extract
├── installer/                    recovery installer (update-binary + updater-script)
├── scripts/
│   ├── preflight.sh
│   ├── prepare-kernel-config.sh
│   ├── fetch-prebuilts.sh
│   ├── make-rootfs-image.sh
│   ├── build-zip.sh
│   ├── prepare-ota.sh
│   └── extract-blobs.sh
└── docs/
    ├── BUILD_ME.md
    ├── INSTALL_ME.md
    └── PORTING_LOG.md
```

## Contribute

1. Build it (or wait for a CI run) and flash it. Every result is useful.
2. Fix one feature at a time and put the fix where it belongs:
   * userspace / permissions -> `device/overlay/system/...`
   * kernel config -> `device/halium.config`
   * boot or kernel arguments -> `deviceinfo`
   * installer bugs -> `installer/META-INF/com/google/android/update-binary`
3. Write what you learned into `docs/PORTING_LOG.md`, including the failing command and the
   fix. A port without a log is a port nobody can continue.
4. When everything works, open a merge request against `ubports/installer-configs` with a
   `sakura.yml`.

## Credits

* **UBports** — Ubuntu Touch, `halium-generic-adaptation-build-tools`, rootfs CI
* **Halium** — `initramfs-tools-halium`, generic GSI (`Halium/android_device_halium_halium`)
* **LineageOS** — `android_system_tools_mkbootimg`, sakura device trees
* **Xiaomi sakura devs**:
  * `geopd/device_xiaomi_sakura` (branch `sapphire`)
  * `mahajant99/device_xiaomi_sakura` (branch `lineage-18.1`)
  * `mahajant99/kernel_xiaomi_msm8953` (branch `lineage-17.1`)
* `KrutosVIP/halium_device_xiaomi_olivelite` — Halium 10 Xiaomi example port
* `itswill00/tanzanite-ubuntu-touch` — reference for the recovery-installer zip format
* **libhybris** — the Android driver compatibility layer

## Links

* UBports porting guide — <https://docs.ubports.com/en/latest/porting/>
* Halium docs — <https://docs.halium.org/en/latest/>
* UBports forum — <https://forums.ubports.com>
* Telegram: porting <https://t.me/ubports_porting> · general <https://t.me/ubports> ·
  Halium <https://t.me/HaliumOS>
* XDA Ubuntu Touch — <https://xdaforums.com/c/ubuntu-touch.2068/>

## License

Build scripts, deviceinfo, overlays and documentation in this repository: MIT-style, use
them freely. Kernel: GPL-2.0 (upstream). Ubuntu Touch and Halium: their own licenses.
Xiaomi vendor blobs are not distributed here — see `proprietary/`.
