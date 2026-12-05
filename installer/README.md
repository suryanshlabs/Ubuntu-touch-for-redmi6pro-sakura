# installer/

The recovery installer that turns the build outputs into a flashable zip.

```
META-INF/com/google/android/update-binary   the whole installer (POSIX shell, /sbin/sh)
META-INF/com/google/android/updater-script   stub the recovery requires
```

`scripts/build-zip.sh` copies this tree into the zip and adds:

```
partitions/boot.img          Halium kernel + initramfs           16,140,288 B
images/rootfs.img.gz         Ubuntu Touch rootfs, ext4, gzipped  974,779,248 B stored
images/android-rootfs.img    Halium 9 GSI (Android 9 / SDK 28)   638,222,336 B
device_sakura.tar.xz         device tarball (not extracted here)  15,466,016 B
META-INF/sakura/build.prop   build identification
```

## What the installer does

1. verifies the device is `sakura` (recovery prop, `/proc/cmdline`, or `/tmp/sakura.force`)
2. mounts `/data` and verifies it is really mounted (FBE-encrypted data aborts here)
3. reads `META-INF/sakura/build.prop` straight out of the zip and checks there is room for
   rootfs (4 GiB) + GSI (609 MiB) + 1 GiB headroom
4. unpacks only `partitions/boot.img` and the manifest into `/data/sakura-ut-install`
   (removed on exit), after checking both large entries are present in the archive
5. checks the boot image against the real boot partition size and refuses if it is larger
6. backs up the current boot image to `/data/media/0/sakura-ut-backup/boot-stock.img`
   (only if that file does not exist yet; a failed `dd` warns and continues)
7. `dd`s `partitions/boot.img` to `/dev/block/by-name/boot`
8. streams `images/rootfs.img.gz` through `gzip -dc` to `/data/rootfs.img`
9. streams `images/android-rootfs.img` to `/data/android-rootfs.img`, removes a stale
   `/data/system.img`, size-checks both images against the manifest
10. writes `/data/sakura-ubuntu-touch-build.prop` and prints the reboot/rollback steps

Nothing outside `/data` and the boot partition is touched, and the script is safe to run
twice (it overwrites the two images and keeps the first boot backup).

## Requirements on the recovery side

* OrangeFox or TWRP for sakura (any recovery with toybox/busybox `unzip`, `gzip`, `dd`,
  `awk`, `getprop`)
* `/data` mounted, ext4, not encrypted (or decrypted by the recovery)
* 5,728 MiB free in `/data` (4 GiB rootfs + 609 MiB GSI + 1 GiB headroom); the installer
  computes this from the zip's manifest and refuses to start below it

`device_sakura.tar.xz` is packaged but nothing in this install path extracts it: the
installer writes only the boot image and the two `/data` images.

## Editing

Keep the script POSIX `sh` (`#!/sbin/sh`): recoveries ship busybox/toybox ash, not bash.
There is no `set -e` on purpose — every risky step has an explicit `|| die "..."`, so the
log says which step failed instead of dying silently.
