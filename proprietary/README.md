# proprietary/

No vendor blobs are stored in this repository. This directory documents where they come
from and when you need them.

## Do I need blobs to build the flashable zip?

**No.** The normal path uses the prebuilt generic Halium 9 arm64 GSI, which already talks
to the vendor partition through libhybris. The vendor partition itself (drivers, firmware,
HALs) comes from the **Android 9** firmware that is already on the phone (sakura's last
firmware, MIUI V12.0.4.0.PDMMIXM, is Android 9 / SDK 28).

You only need blobs if you want to:

* rebuild the Halium GSI yourself (`android_device_halium_halium`, halium-9.0), or
* build a device-specific Android system image instead of the generic GSI, or
* debug a HAL that is missing from the generic GSI.

## Sources

| What | Where | Notes |
| --- | --- | --- |
| Android 9 vendor tree | `vendor/xiaomi/sakura` from an Android 9 (Pie) ROM | extracted from the ROM, not redistributable here |
| Stock firmware | Xiaomi `sakura` **Android 9** fastboot ROM (MIUI V12.0.4.0.PDMMIXM) | `vendor.img`, `system.img`, `firmware_mnt` |
| Any Pie sakura ROM | latest official/unofficial `sakura` build with `ro.vendor.build.version.sdk=28` | easiest source: unpack `vendor.img` |

Blobs must always come from a **sakura Android 9 / SDK 28** firmware, never from a newer
Android base — a Halium 9 port links against the Android 9 vendor HAL ABI.

## Extracting

```bash
# from a connected device running Android 9 (vendor SDK 28)
./scripts/extract-blobs.sh --adb

# or from an unpacked ROM directory (system/vendor/ tree on disk)
./scripts/extract-blobs.sh --dir /path/to/unpacked_rom

# just look at what would be copied
./scripts/extract-blobs.sh --list /path/to/unpacked_rom
```

Output lands in `vendor/xiaomi/sakura/proprietary/` plus a generated
`vendor/xiaomi/sakura/sakura-vendor.mk`. Both are git-ignored on purpose.

## Not included, and why

Nothing in `proprietary/` is GPL-clean to redistribute: the Xiaomi blobs are proprietary,
and the firmware images are also carrier/Xiaomi licensed. Keep them local; do not open a PR
that adds them.
