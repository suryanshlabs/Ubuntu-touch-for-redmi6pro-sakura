# Installing on Redmi 6 Pro (sakura)

**Read this whole page before flashing.** This replaces your OS — it is *not* a dual-boot
install and there is no boot menu. The installer overwrites the boot image with the Halium
kernel and initramfs, so the phone boots straight into Ubuntu Touch and Android stops
booting. Only the Ubuntu Touch rootfs and the Halium GSI are stored as files in `/data`.
The Ubuntu rootfs is kept as two files in `/data` only because sakura's 3.0 GiB system
partition cannot hold the 4 GiB image; Android's own files there are left untouched, and
flashing the saved boot image back brings Android.

This page describes the package this branch builds,
**`sakura-ut24.04-halium9-v0.1.9-<date>-<commit>.zip`**: Ubuntu Touch 24.04,
**Halium 9**, Android 9 base.

> **The same zip supports both flash methods.** Method A (USB OTG) and Method B (ADB
> Sideload) both run the same common installer backend
> (`META-INF/com/google/android/update-binary`); only the package path/handle
> differs. Do not create separate OTG and ADB Sideload zips.
>
> The zip **never formats, repartitions or wipes `/data`**. The manual preparation in
> step 1 is required and is separate from the zip.

> **Status:** the zip produced by this repository has **never been flashed to hardware**.
> Treat the first flash as an experiment on a phone whose data you can lose.

> **Installer banner.** The installer checks that the device reports `sakura` and that
> the vendor SDK reads `28` (Android 9 requirement), detects the source method from the
> package path (OTG vs ADB Sideload), validates the zip against
> `META-INF/sakura/manifest` (entry, destination, mode, size, sha256), installs and
> verifies every payload into `/data`, creates a verified backup of the current boot
> partition at `/data/sakura-ut-backup/boot-before-install.img`, then flashes the Halium
> boot image last and reads the boot partition back. A failure at any step aborts
> before the boot partition is modified.

---

## 1. Prerequisites

| Requirement | Why | How |
| --- | --- | --- |
| Unlocked bootloader | nothing can be flashed otherwise | Xiaomi Mi Unlock: 7-day waiting period, Windows tool or a Windows VM, then `fastboot oem unlock` |
| OrangeFox (or TWRP) for sakura | the installer is a recovery zip | `fastboot flash recovery OrangeFox-sakura.img`, then boot straight into recovery |
| **Android 9 firmware**, vendor SDK 28 | the Halium GSI links against the vendor HALs, and sakura's last firmware is Android 9 | MIUI **V12.0.4.0.PDMMIXM** or any ROM whose vendor partition is SDK 28; check with `adb shell getprop ro.vendor.build.version.sdk` (must print `28`) |
| `/data` formatted as **ext4** and **not encrypted** | the Halium 9 initramfs mounts `/data` itself and has no FBE/FDE support; ext2/ext3/f2fs are rejected | see step 1 |
| ~5.4 GiB free in `/data` | staging + final payloads (rootfs 4 GiB + GSI 609 MiB + boot 16 MiB) + boot backup + ~8% ext4 overhead + 256 MiB margin, computed from the zip's manifest; the zip itself (~1.2 GB) is also on the phone/recovery | check with `df -h /data` (the installer fails closed if `df` cannot read it) |
| A PC with `adb`/`fastboot` | backups and rollback | `sudo apt install android-tools-adb android-tools-fastboot` |

A **LineageOS 17.1 / Android 10 base is not required and is not what this build targets.**
Earlier revisions (v0.1.0–v0.1.5) shipped an Android 10 / SDK 29 GSI; those are superseded.

Ubuntu Touch does **not** support FBE-encrypted `/data`. If your Android install uses file
based encryption (all Android 9+ builds do by default), the recovery must decrypt it with
your PIN/pattern. If your recovery cannot, the only path is formatting `/data` (Android
data is lost).

## 2. Prepare the phone (manual)

The zip assumes `/data` is already formatted and empty.

1. Boot into OrangeFox (Power + Volume Down -> *Recovery*).
2. Open **Format Data** and manually confirm it. This clears the userdata
   contents and prepares a clean Data partition.
3. **Reboot OrangeFox back into Recovery** (part of the procedure).
4. Open **Wipe** and manually wipe: **System**, **Cache**, **Dalvik / ART Cache**.
   The user does this manually; the zip does not format or wipe anything.

Do not expect the zip to format Data or to perform these wipes.

## 3. Flash the zip (either method)

The zip is about 1.2 GB. Keep it on a USB pendrive (Method A) or on a PC (Method B);
both are the same file.

### Method A: USB OTG

1. Keep the Ubuntu Touch ZIP on a USB pendrive.
2. Connect the pendrive using USB OTG.
3. In OrangeFox: *Install* -> browse to **USB OTG storage** -> select the
   Ubuntu Touch ZIP -> swipe to flash.
4. The installer finds the package at its real OTG mount path (paths with
   spaces are handled; the source may be read-only).

### Method B: PC ADB Sideload

1. Keep the same ZIP on a PC.
2. In OrangeFox, use its ADB Sideload feature and start the sideload
   operation.
3. Send the Ubuntu Touch ZIP from the PC.
4. OrangeFox receives and executes the recovery package; the package
   may be exposed at a temporary/recovery-specific location.

## 4. What the installer does, in order

Confirmed against `installer/META-INF/com/google/android/update-binary` in this branch:

1. Aborts unless the device reports `sakura` and the vendor SDK reads `28`.
2. Detects the source: the zip path recovery passes as an argument;
   otherwise it looks only in recovery temp locations. The method
   (USB OTG / ADB Sideload) is detected from the package path's mount
   in `/proc/mounts` (recovery-internal `/tmp`, `/cache`, `/sideload` ->
   ADB; removable/external mounts incl. `fuseblk`/exFAT -> OTG), or forced
   with `SAKURA_SOURCE_METHOD`. ADB Sideload follows the verified
   AOSP/TWRP contract (`update-binary <api> <status_fd> <package-path>`,
   package served at `/sideload/package.zip`).
3. Validates the zip: all required entries are present
   (`images/rootfs.img.gz`, `images/android-rootfs.img`,
   `partitions/boot.img`, `device_sakura.tar.xz`,
   `META-INF/sakura/build.prop`, `META-INF/sakura/manifest`).
4. Checks `/data`: userdata is mounted there (from `/proc/mounts`, not a
   bare directory), mounted only when needed, source/filesystem verified,
   strictly ext4, writable. Never formats or wipes it.
5. Reads `META-INF/sakura/manifest` and checks every entry's
   destination, mode, size and sha256.
6. Checks storage: staging/final payloads (rootfs 4 GiB + GSI 609 MiB +
   boot + build prop) + boot backup + ~8% ext4 overhead + 256 MiB
   margin. Fails closed when `df` fails or its output is unreadable.
7. Stages every payload (rootfs via `gzip -dc`, GSI and boot and
   build.prop as copies, device tarball integrated) and verifies
   size + sha256 for each.
8. Installs into `/data`: `/data/rootfs.img`,
   `/data/android-rootfs.img`, `/data/sakura-ubuntu-touch-build.prop`.
9. Verifies each installed file against the manifest.
10. Validates the Halium boot image: header magic must be `ANDROID!`,
    size must fit the boot partition.
11. Preserves a valid existing boot backup (never overwriting it with a
    Halium image) and aborts on an invalid one. Otherwise creates a
    fresh backup of the current boot partition at
    `/data/sakura-ut-backup/boot-before-install.img`, verifies it
    byte-for-byte against the partition, and writes
    `/data/sakura-ut-backup/boot-before-install.meta`
    (device, timestamp, original size, sha256,
    `backup_kind=stock|halium-preinstall`, `verified=yes`).
12. Flashes the Halium boot image **last**: `dd` to the boot partition,
    `sync`, read back, compare byte-for-byte with the image, and
    require the `ANDROID!` magic in the read-back.

Nothing outside `/data` and the boot partition is touched. The order is
deliberate: steps 8-9 touch only `/data`, so a failure there leaves
Android's boot image in place and the phone still boots Android.

### Example console output (trimmed)

```
[*] Device check passed (sakura)
[*] Vendor compatibility established (Android SDK 28, required 28)
[*] Installation source: USB OTG (<zip path>)
[*] ZIP package is valid and contains all required payloads
[*] /data mounted from <source> as ext4
[*] /data is writable
[*] Manifest META-INF/sakura/manifest: 26 entries
[*] Free space check passed (N MiB available, M MiB needed incl. staging, boot backup, ext4 overhead and margin)
[*] images/rootfs.img.gz verified in staging (gunzip)
[*] images/android-rootfs.img verified in staging (copy)
[*] partitions/boot.img verified in staging (boot)
[*] device_sakura.tar.xz verified in staging (integrated)
[*] META-INF/sakura/build.prop verified in staging (copy)
[*] /data/rootfs.img verified (size and sha256 match the manifest)
[*] /data/android-rootfs.img verified (size and sha256 match the manifest)
[*] Boot image is 16140288 bytes, header OK, partition capacity OK
[*] Boot backup created and verified at /data/sakura-ut-backup/boot-before-install.img (N bytes, kind=stock)
[*] Boot partition written and verified byte-for-byte (16140288 bytes)
[+] Ubuntu Touch 24.04 for sakura has been installed.
```

A failure prints a specific message (e.g. `Unsupported device`,
`ZIP package unavailable`, `Invalid ZIP`, `Missing payload: …`,
`Checksum mismatch for …`, `/data is not mounted` (or cannot be mounted),
`Unsupported filesystem … ext4 is required`, `/data is not writable`,
`Storage preflight failed` (`df` unusable), `Insufficient storage`,
`Failed to extract …`, `Boot backup failed`,
`Existing boot backup … refusing to overwrite it`,
`Boot read-back is N bytes, expected M`,
`Boot read-back is … not equal to …`) and never prints the success
message.

The same output is saved to `/data/sakura-ut-backup/install.log`, so a
failed flash can still be diagnosed after recovery scrolls the screen
away.

4. Reboot to **system** (not recovery, not bootloader — the first boot
   must not go through fastboot, it would only boot Android's kernel).
   First boot takes 5-10 minutes; the screen stays dark for a while.

## 5. What the zip contains

| Entry in the zip | Bytes | Becomes / what it is |
| --- | --- | --- |
| `partitions/boot.img` | 16,140,288 | written to the `boot` partition (kernel 12,028,978 + ramdisk 4,107,151, 2048-byte pages, `second_size=0`); written unpadded |
| `images/rootfs.img.gz` | 974,764,356 (stored) | `/data/rootfs.img`, exactly 4,294,967,296 bytes (4 GiB ext4 after gunzip) |
| `images/android-rootfs.img` | 638,222,336 | `/data/android-rootfs.img`, Halium 9 (Android 9 / SDK 28) GSI, raw ext4 |
| `META-INF/sakura/build.prop` | 515 | copied to `/data/sakura-ubuntu-touch-build.prop` |
| `device_sakura.tar.xz` | 15,466,564 | device tarball; integrated into `rootfs.img` at build time (overlay store at `/opt/halium-overlay`) |
| `META-INF/sakura/manifest` | 1,826 | required payloads, destinations, sizes and sha256; the installer refuses anything that does not match |
| `META-INF/com/google/android/update-binary` | ~25 KB | the common installer backend (also inside `META-INF/com/google/android/updater-script`) |

The device tarball is **not** extracted by the installer: it is already
inside the rootfs image.

Sanity-check a download before flashing:

```bash
sha256sum -c sakura-ut24.04-halium9-*.zip.sha256
unzip -l sakura-ut24.04-halium9-*.zip   # entries, sizes as above
```

## 6. First boot

* 5-10 minutes is normal. The screen stays dark/backlit for several
  minutes while the rootfs is resized and the Android container starts.
* Then the Lomiri welcome wizard appears (language, Wi-Fi, no Google
  account).
* If nothing happens after 15 minutes, connect USB and check the kernel
  log from a PC:

```bash
sudo apt install android-tools-adb
adb devices            # if adb sees the phone, the kernel + initramfs work
adb shell dmesg | tail -50
```

* If `adb devices` shows nothing, the kernel did not reach the initramfs —
  see below.

### Reading the kernel log when nothing comes up

This kernel has `CONFIG_PSTORE=y`, `CONFIG_PSTORE_RAM=y` and
`CONFIG_PSTORE_CONSOLE=y`, and the boot image carries a
`ramoops@9ff00000` node in **sakura's own** device tree, so a panic
or hang is kept in RAM. A hook in the boot ramdisk mounts the pstore
filesystem and copies those records to the userdata partition on the
next boot, where recovery can read them without any special kernel:

```bash
ls /data/pstore-logs/                 # in recovery, after one failed boot + one more boot
cat /data/pstore-logs/latest          # -> e.g. boot-1
cat /data/pstore-logs/boot-1/console-ramoops-0
```

`pstore-logs` is at the root of the **userdata partition**, which
recovery mounts as `/data`. Inside a booted Ubuntu Touch, `/data` is a
symlink to `/android/data`, so look in `/userdata/pstore-logs` there
instead.

Before that second boot the records are only in `/sys/fs/pstore`. Full
procedure: [docs/BOOT_LOG_COLLECTION.md](BOOT_LOG_COLLECTION.md).

## 7. Rollback to Android

The installer backs up the current boot partition **before** overwriting
it, at:

```text
/data/sakura-ut-backup/boot-before-install.img
/data/sakura-ut-backup/boot-before-install.meta
```

A valid existing backup is preserved on re-runs: it is never overwritten
with the already-installed Halium image. `.meta` records
`backup_kind=stock` (first install) or `backup_kind=halium-preinstall`
(re-run without a stock backup). The backup is a dump of the whole
`boot` partition (partition size, not the 16,140,288-byte Halium image),
verified byte-for-byte against the partition. Details that matter:

* The backup is stored **inside `/data`**, so a later **Format Data**
  (step 2) erases it. Export it if you need it after a format.
* To return to Android, flash the backup back to the boot partition:

```bash
fastboot flash boot /data/sakura-ut-backup/boot-before-install.img
fastboot reboot
```

or from OrangeFox: *Install image -> boot-before-install.img -> Boot*.

## 8. Where things live after installation

| Path | Size | What |
| --- | --- | --- |
| `/data/rootfs.img` | 4,294,967,296 bytes | Ubuntu Touch rootfs, ext4 |
| `/data/android-rootfs.img` | 638,222,336 bytes | Halium 9 GSI (Android 9 / SDK 28), mounted at `/android` |
| `/data/sakura-ubuntu-touch-build.prop` | few hundred bytes | build identification, copied from the zip's `META-INF/sakura/build.prop` |
| `/data/sakura-ut-backup/boot-before-install.img` | whole `boot` partition | backup of the boot as it was before the flash |
| `/data/sakura-ut-backup/boot-before-install.meta` | few lines | device, timestamp, original size, sha256, `backup_kind`, `verified=yes` |
| `/data/sakura-ut-backup/install.log` | small | installer log |
| `/data/pstore-logs/boot-N/` | small | kernel/pmsg records copied out of ramoops by the boot ramdisk, one directory per boot |
| `/dev/block/by-name/boot` | partition size, 64 MiB upper bound | Halium kernel + initramfs (replaces Android's boot); the image is 16,140,288 bytes and is written unpadded |

`/data/system.img` is not used by this install path; the Halium 9 GSI
(`/data/android-rootfs.img`) is the Android system image.

## 9. Troubleshooting

| Symptom | Likely cause |
| --- | --- |
| Installer aborts with *\"Unsupported device\"* | recovery reports a different codename; check with `adb shell getprop ro.product.device` |
| Installer aborts with *\"Vendor compatibility check failed\"* | `ro.vendor.build.version.sdk` is not `28` (or unreadable); the Halium 9 GSI requires Android 9 / SDK 28 |
| *\"ZIP package unavailable\"* | no readable zip at the passed path or in the recovery temp locations; check the source (OTG pendrive / ADB sideload) |
| *\"Invalid ZIP\"* | the file is not a zip archive |
| *\"Missing payload: … is not in the zip\"* | the zip is incomplete or was built without that entry |
| *\"Checksum mismatch for …\"* | a payload does not match the manifest sha256/size |
| *\"/data is not mounted\"* | encrypted `/data` the recovery cannot decrypt, or f2fs/exFAT; decrypt or reformat as ext4 |
| *\"/data is not writable\"* | `/data` is mounted read-only; remount read-write in recovery and retry |
| *\"Unsupported filesystem: … ext4 is required\"* | ext2/ext3/f2fs/FBE; format `/data` as ext4 manually in step 2 |
| *\"Storage preflight failed\"* | `df` failed or returned unreadable output; the installer refuses to extract or touch boot — retry after fixing the recovery/`df` |
| *\"Insufficient storage …\"* | below the computed ~5,437 MiB (staging + payloads + boot backup + overhead + margin); the message prints both numbers |
| *\"Existing boot backup … refusing to overwrite it\"* | the backup or its `.meta` is corrupt; restore/remove it manually (a Halium image must not replace a stock backup) |
| Installer aborts with *\"boot.img is N bytes but the boot partition is only M bytes\"* | the image does not fit this unit's boot partition; do not force it |
| *\"Could not back up the boot partition"* | `/data` ran out of space or the read failed. Nothing was written to `boot`; free space and retry, or take your own boot backup in recovery |
| *\"Boot read-back is … not equal to …\"* | the boot write did not stick; re-flash `boot-before-install.img` from recovery; the phone is still recoverable |
| Stuck on the Xiaomi logo, no USB device at all | the kernel never reached the initramfs. Boot once more and read `/data/pstore-logs/boot-*/` from recovery (see above), or try `/sys/fs/pstore` |
| `adb` works, then the phone reboots by itself | the initramfs mounted `/data` but could not find or mount `/data/rootfs.img`; reflash the zip and check `/data/sakura-ut-backup/install.log` |
| Boot loop after the logo, then recovery | rootfs image missing/corrupt: check `/data/rootfs.img` is exactly 4,294,967,296 bytes |
| Black screen, `adb` works, no UI | Mir/Adreno problem — check `adb shell systemctl status lomiri`, `journalctl -b` |
| UI appears but scrolling and animations stutter badly | the compositor may be on the llvmpipe software renderer. Check `eglinfo -B`: a renderer of `llvmpipe`/`softpipe` means EGL did not reach the Adreno driver. Confirm `/dev/kgsl-3d0` is `root:android_graphics 0660`; see [GPU_AUDIT.md](GPU_AUDIT.md) |
| Wi-Fi/modem dead, everything else fine | the Halium 9 GSI is not matching the Android 9 vendor blobs; flash MIUI V12.0.4.0.PDMMIXM (SDK 28 vendor) and reinstall |
| Touch inverted / wrong axis | panel variant; needs a device-specific kernel dts fix, see `docs/PORTING_LOG.md` |

## 10. Mock tests

`tests/run-mock-tests.sh` builds a small synthetic recovery zip with the same manifest
structure and runs the installer against fake `getprop`, a fake `/data` directory and a
fake boot partition file and a synthetic `/proc/mounts`. It covers the happy path (OTG
and ADB Sideload), zip paths with spaces, read-only source, missing/invalid zip,
wrong device, data directory without a partition mount, strict ext4 (ext2 rejected),
`df` failure and unreadable `df` output (fail-closed, nothing extracted), OTG on a
`fuseblk` mount (not misclassified as ADB), the sideload package path in argument 3,
missing/truncated rootfs, bad GSI checksum, bad boot header, boot image larger than
the partition, boot backup failure, existing stock backup preservation on re-run,
invalid backup refusal, the `halium-preinstall` backup kind, and that boot stays
untouched by every failure. Run it with `bash tests/run-mock-tests.sh`.
