# Installing on Redmi 6 Pro (sakura)

**Read this whole page before flashing.** This replaces your OS — it is *not* a dual-boot
install and there is no boot menu. The installer overwrites the boot image with the Halium
kernel and initramfs, so the phone boots straight into Ubuntu Touch and Android stops booting.
The Ubuntu rootfs is kept as two files in `/data` only because sakura's 3.0 GiB system
partition cannot hold the 4 GiB image; Android's own files there are left untouched, and
flashing the saved `boot-stock.img` brings Android back.

This page describes the package this branch builds, **`sakura-ut24.04-halium9-v0.1.8-…zip`**:
Ubuntu Touch 24.04, **Halium 9**, Android 9 base.

> **Changes since the published `v0.1.7-beta` zip:** the device tarball
> (`device_sakura.tar.xz`) is now integrated into `rootfs.img` at build time, so the
> rootfs carries the kernel modules and the UBports overlay store at
> `/opt/halium-overlay`; the installer now preserves a verified Android boot backup across
> repeat installations (saving a differing current boot as `boot-previous.img`); and the
> device-tarball extraction in `make-rootfs-image.sh` is strict and validated against the
> overlay-store layout. The installer still writes `/data/rootfs.img` and
> `/data/android-rootfs.img` first and replaces the boot partition last; the boot partition
> is read back after writing; and the pstore hook mounts the pstore filesystem before reading it.

> **Status:** the zip produced by this repository has **never been flashed to hardware**.
> Treat the first flash as an experiment on a phone whose data you can lose.

> **Installer banner.** The installer prints `Halium 9 / arm64 - recovery installer`, and
> `/data/sakura-ubuntu-touch-build.prop` (written by the installer) says
> `sakura.build.halium=halium9`. Zips older than the one this page describes printed
> `Halium 10` there; that string was cosmetic, but such a zip also carries the older,
> weaker installer described in section 8.

---

## 1. Prerequisites

| Requirement | Why | How |
| --- | --- | --- |
| Unlocked bootloader | nothing can be flashed otherwise | Xiaomi Mi Unlock: 7-day waiting period, Windows tool or a Windows VM, then `fastboot oem unlock` |
| OrangeFox (or TWRP) for sakura | the installer is a recovery zip | `fastboot flash recovery OrangeFox-sakura.img`, then boot straight into recovery |
| **Android 9 firmware**, vendor SDK 28 | the Halium GSI links against the vendor HALs, and sakura's last firmware is Android 9 | MIUI **V12.0.4.0.PDMMIXM** or any ROM whose vendor partition is SDK 28; check with `adb shell getprop ro.vendor.build.version.sdk` (must print `28`) |
| `/data` formatted as **ext4** and **not encrypted** | the Halium 9 initramfs mounts `/data` itself and has no FBE/FDE support | see step 2 |
| ~5.7 GiB free in `/data` **after** copying the zip there (about 6 GB) | rootfs (4 GiB) + GSI (609 MiB) + 1 GiB headroom, written once straight from the zip; the installer computes this from the zip's manifest and refuses to start below it. The 1.2 GB zip itself is already counted as used by `df` | check with `df -h /data` |
| A PC with `adb`/`fastboot` | backups and rollback | `sudo apt install android-tools-adb android-tools-fastboot` |

A **LineageOS 17.1 / Android 10 base is not required and is not what this build targets.**
Earlier revisions of this repository and its older releases (v0.1.0–v0.1.5, named
`…-halium10-…`) shipped an Android 10 / SDK 29 GSI; those are superseded.

Ubuntu Touch does **not** support FBE-encrypted `/data`. If your Android install uses file
based encryption (all Android 9+ builds do by default), the recovery must decrypt it with
your PIN/pattern. If your recovery cannot, the only path is formatting `/data` (Android data
is lost).

## 2. Prepare the phone

1. Boot into OrangeFox (Power + Volume Down -> *Recovery*).
2. *Wipe -> Advanced Wipe -> Data -> Repair or Change File System -> ext4*.
   Keep the filesystem as ext4; do **not** choose f2fs.
3. If you want to keep Android data, do **not** format — instead make sure recovery can
   decrypt `/data` (it asks for the PIN when you open the *Files* tab). If it cannot
   decrypt, stop: this install would corrupt your Android data.
4. Back up `boot` (the recovery can do it: *Backup -> Boot*). The installer also writes
   `/sdcard/sakura-ut-backup/boot-stock.img` before touching anything.

## 3. Flash

1. Copy the zip to internal storage (`adb push sakura-ut24.04-halium9-v0.1.8-*.zip /sdcard/`).
2. In OrangeFox: *Install -> select the zip -> swipe to confirm*.
3. Watch the log. What the shipped installer actually prints:

```
[*] Device check passed (sakura)
[*] /data mounted
[*] Free space check passed (<N> MiB available, 5728 MiB needed)
[*] Boot image checked (16140288 bytes, header OK)
[*] Writing /data/rootfs.img (usually 2-4 minutes)...
[*] /data/rootfs.img written (4294967296 bytes)
[*] Writing /data/android-rootfs.img
[*] /data/android-rootfs.img written (638222336 bytes)
[*] Boot image fits the partition (16140288 of <N> bytes, unpadded)
[*] Backing up the current boot image to /data/media/0/sakura-ut-backup
[*] Boot image backed up and synced (<N> bytes)
[*] Flashing Halium boot image to /dev/block/by-name/boot
[*] Boot partition written and verified
[*] Data written and synced.
[+] Ubuntu Touch 24.04 for sakura has been installed.
```

The space figure is computed from the zip's own manifest, not hard-coded, so it tracks the
real image sizes. The two `/data` images are written *before* the boot partition is
touched: any failure up to that point leaves Android booting normally.

The same output is saved to `/sdcard/sakura-ut-install.log`, so a failed flash can still be
diagnosed after recovery scrolls the screen away.

4. Reboot to **system** (not recovery, not bootloader — the first boot must not go through
   fastboot, it would only boot Android's kernel).

## 4. Fastboot alternative (no recovery zip)

If you only want the boot image (for example to debug the kernel), the zip also contains it:

```bash
unzip -o sakura-ut24.04-halium9-*.zip partitions/boot.img
fastboot flash boot partitions/boot.img
fastboot reboot
```

This alone will **not** give you a working Ubuntu Touch: `/data/rootfs.img` and
`/data/android-rootfs.img` must exist. Use the recovery zip for a full install.

## 5. What the zip contains

The image sizes below are the audited ones. `boot.img` and `images/android-rootfs.img` are
unchanged from the published v0.1.7-beta asset, but `rootfs.img.gz` now differs: the device
tarball (`device_sakura.tar.xz`) is integrated into the rootfs at build time, so the rootfs
image carries the kernel modules and the UBports overlay store at `/opt/halium-overlay`
(`/opt/halium-overlay/lib/modules/<kernel-version>/...`). The installer itself does not
extract the tarball at install time.

| Entry in the zip | Bytes | Becomes / what it is |
| --- | --- | --- |
| `partitions/boot.img` | 16,140,288 | written to the `boot` partition (kernel 12,028,978 + ramdisk 4,107,151, 2048-byte pages, `second_size=0`) |
| `images/rootfs.img.gz` | 974,779,248 (stored) | `/data/rootfs.img`, exactly 4,294,967,296 bytes (4 GiB ext4 after gunzip) |
| `images/android-rootfs.img` | 638,222,336 (deflated to 212,012,538) | `/data/android-rootfs.img`, Halium 9 (Android 9 / SDK 28) GSI, raw ext4 |
| `META-INF/sakura/build.prop` | 515 | read for the space check, copied to `/data/sakura-ubuntu-touch-build.prop` |
| `device_sakura.tar.xz` | 15,466,016 | device tarball; integrated into `rootfs.img` at build time (overlay store at `/opt/halium-overlay`) |
| `META-INF/com/google/android/update-binary` | ~13 KB | the installer |

Sanity-check a download before flashing:

```bash
sha256sum -c sakura-ut24.04-halium9-v0.1.8-*.zip.sha256
unzip -l sakura-ut24.04-halium9-v0.1.8-*.zip   # entries, sizes as above
```

## 6. First boot

* 5-10 minutes is normal. The screen stays dark/backlit for several minutes while the
  rootfs is resized and the Android container starts.
* Then the Lomiri welcome wizard appears (language, Wi-Fi, no Google account).
* If nothing happens after 15 minutes, connect USB and check the kernel log from a PC:

```bash
sudo apt install android-tools-adb
adb devices            # if adb sees the phone, the kernel + initramfs work
adb shell dmesg | tail -50
```

* If `adb devices` shows nothing, the kernel did not reach the initramfs — see below.

### Reading the kernel log when nothing comes up

This kernel has `CONFIG_PSTORE=y`, `CONFIG_PSTORE_RAM=y` and `CONFIG_PSTORE_CONSOLE=y`, and
the boot image carries a `ramoops@9ff00000` node in **sakura's own** device tree, so a panic
or hang is kept in RAM. A hook in the boot ramdisk mounts the pstore filesystem and copies
those records to the userdata partition on the next boot, where recovery can read them
without any special kernel:

```bash
ls /data/pstore-logs/                 # in recovery, after one failed boot + one more boot
cat /data/pstore-logs/latest          # -> e.g. boot-1
cat /data/pstore-logs/boot-1/console-ramoops-0
```

`pstore-logs` is at the root of the **userdata partition**, which recovery mounts as
`/data`. Inside a booted Ubuntu Touch, `/data` is a symlink to `/android/data`, so look in
`/userdata/pstore-logs` there instead. Each boot gets its own `boot-N` directory, so a later
healthy boot never overwrites the log of the boot that failed.

Before that second boot the records are only in `/sys/fs/pstore`. Full procedure:
[docs/BOOT_LOG_COLLECTION.md](BOOT_LOG_COLLECTION.md).

## 7. Rollback to Android

The installer backs up the current boot image **before** writing anything, as a raw
whole-partition read:

```bash
adb pull /sdcard/sakura-ut-backup/boot-stock.img
adb reboot bootloader
fastboot flash boot boot-stock.img
fastboot reboot
```

or from OrangeFox: *Install image -> boot-stock.img -> Boot*.

Two details that matter:

* A verified Android boot backup is preserved across repeat installations: if
  `/sdcard/sakura-ut-backup/boot-stock.img` already exists and is a valid Android boot
  image, it is left untouched. When the currently installed boot image differs from it
  (for example on a re-install over Ubuntu Touch), a separate verified copy is saved as
  `/sdcard/sakura-ut-backup/boot-previous.img`. The original stock backup is never
  destroyed automatically.
* The backup is a dump of the whole `boot` partition (partition size, not the 16,140,288-byte
  Halium image), so it restores exactly what was there.
* The backup is now a hard requirement: if the dump fails, or the resulting file is not the
  full partition size, the installer **aborts before writing anything to `boot`**. It is
  synced to disk before the boot partition is overwritten.
* After writing, the installer reads the first block of the boot partition back and aborts
  if it does not start with `ANDROID!`, so a rejected write is not reported as success.

To remove the Ubuntu files as well (they are just two files in `/data`):

```bash
adb shell rm -f /data/rootfs.img /data/android-rootfs.img /data/sakura-ubuntu-touch-build.prop
adb shell rm -rf /data/pstore-logs
```

## 8. What the installer does, in order

Confirmed against `installer/META-INF/com/google/android/update-binary` in this branch:

1. Aborts unless the device reports `sakura` (an exact `ro.product.device` match,
   `/proc/cmdline`, or an explicit `/tmp/sakura.force` escape hatch).
2. Mounts `/data` (`mount /data`, then `mount -t ext4 /dev/block/by-name/userdata` if
   needed) and aborts if neither `/data/media` nor `/data/lost+found` appears — that is the
   encrypted-or-wrong-filesystem case. Writing a probe file proves `/data` is writable.
3. Reads `META-INF/sakura/build.prop` from the zip, requires 4 GiB + 609 MiB + 1 GiB free
   (5,728 MiB) and aborts below that.
4. Unpacks only `partitions/boot.img` and the manifest into `/data/sakura-ut-install`
   (removed on exit); checks both large entries exist in the archive, that the boot image
   starts with `ANDROID!`, and that its size matches the manifest.
5. Streams `images/rootfs.img.gz` through `gzip -dc` into `/data/rootfs.img` and checks the
   exact byte count from the manifest (a short **or** long file is refused).
6. Streams `images/android-rootfs.img` into `/data/android-rootfs.img`, same exact check.
7. Removes a stale `/data/system.img` (the initramfs would prefer it over
   `android-rootfs.img`) and writes `/data/sakura-ubuntu-touch-build.prop`.
8. Resolves the `boot` block device, verifies it is a block device, and compares the image
   against the real partition size from `/sys/class/block/*/size`.
9. Backs up the whole `boot` partition to `/sdcard/sakura-ut-backup/boot-stock.img` (that is
   `/data/media/0/sakura-ut-backup`), or reuses an existing backup of the full partition
   size. A failed `dd`, or one that produces a short file, **aborts** with `boot` untouched.
   The backup is `sync`ed before anything else happens.
10. `dd`s `partitions/boot.img` over the boot partition, `sync`s, then reads the first block
    back and aborts unless it starts with `ANDROID!`.

Nothing is staged twice, so peak use is the two images plus the zip. The order is
deliberate: steps 5-7 touch only `/data`, so a failure there leaves Android's boot image in
place and the phone still boots Android.

It writes nothing outside the `boot` partition and `/data`; `/system`, `/vendor`, `recovery`
and the modem/firmware partitions are untouched.

## 9. Troubleshooting

| Symptom | Likely cause |
| --- | --- |
| Installer aborts with *"This package is for sakura"* | recovery reports a different codename; create `/tmp/sakura.force` in recovery (`adb shell touch /tmp/sakura.force`) only if you are certain |
| *"/data is not mounted"* | encrypted `/data` the recovery cannot decrypt, or f2fs — reformat as ext4 |
| *"Not enough free space"* | `/data` has less than 5,728 MiB free; the message prints both numbers. Delete files or an older `/data/rootfs.img` |
| Any other abort message | the message quotes the real error, and `/sdcard/sakura-ut-install.log` holds the whole log up to the failure |
| Installer aborts with *"boot.img is N bytes but the boot partition is only M bytes"* | the image (16,140,288 bytes) does not fit this unit's boot partition; do not force it |
| Stuck on the Xiaomi logo, no USB device at all | the kernel never reached the initramfs. Boot once more and read `/data/pstore-logs/boot-*/` from recovery (see above), or try `/sys/fs/pstore` |
| *"Could not back up the boot partition"* | `/data` ran out of space or the read failed. Nothing was written to `boot`; free space and retry, or take your own boot backup in recovery |
| *"The boot partition does not contain an Android boot image after writing"* | the write did not stick. Re-flash `boot-stock.img` from recovery; the phone is still recoverable |
| `adb` works, then the phone reboots by itself | the initramfs mounted `/data` but could not find or mount `/data/rootfs.img`; reflash the zip and check `/sdcard/sakura-ut-install.log` |
| Boot loop after the logo, then recovery | rootfs image missing/corrupt: check `/data/rootfs.img` is exactly 4,294,967,296 bytes |
| Black screen, `adb` works, no UI | Mir/Adreno problem — check `adb shell systemctl status lomiri` and `journalctl -b` |
| Wi-Fi/modem dead, everything else fine | the Halium 9 GSI is not matching the Android 9 vendor blobs; flash MIUI V12.0.4.0.PDMMIXM (SDK 28 vendor) and reinstall |
| Touch inverted / wrong axis | panel variant; needs a device-specific kernel dts fix, see `docs/PORTING_LOG.md` |

## 10. Where things live

| Path | Size | What |
| --- | --- | --- |
| `/dev/block/by-name/boot` | partition size, 64 MiB upper bound | Halium kernel + initramfs (replaces Android's boot); the image is 16,140,288 bytes and is written unpadded |
| `/data/rootfs.img` | 4,294,967,296 bytes | Ubuntu Touch rootfs, ext4 |
| `/data/android-rootfs.img` | 638,222,336 bytes | Halium 9 GSI (Android 9 / SDK 28), mounted at `/android` |
| `/data/sakura-ubuntu-touch-build.prop` | few hundred bytes | build identification, copied from the zip's `META-INF/sakura/build.prop` |
| `/data/pstore-logs/boot-N/` | small | kernel/pmsg records copied out of ramoops by the boot ramdisk, one directory per boot; `latest` names the newest |
| `/sdcard/sakura-ut-backup/boot-stock.img` | whole `boot` partition | original Android boot image, written once before the first flash |
| `/sdcard/sakura-ut-install.log` | small | installer log |
