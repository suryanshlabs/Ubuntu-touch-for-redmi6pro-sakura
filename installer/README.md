# installer/

The common recovery installer backend. The **same zip** is used for both source methods
(USB OTG and ADB Sideload); only the package path/handle handed to the script differs.

```text
META-INF/com/google/android/update-binary   the whole installer (POSIX sh)
META-INF/com/google/android/updater-script   stub the recovery requires
META-INF/sakura/build.prop                 build identification (copied to /data)
META-INF/sakura/manifest                  trusted build-generated payload manifest
```

`scripts/build-zip.sh` copies `installer/` into the zip and adds:

```text
partitions/boot.img          Halium kernel + initramfs           16,140,288 B
images/rootfs.img.gz         Ubuntu Touch rootfs, ext4, gzipped  974,764,356 B stored
images/android-rootfs.img    Halium 9 GSI (Android 9 / SDK 28)   638,222,336 B
device_sakura.tar.xz         device tarball (integrated into rootfs at build time)
META-INF/sakura/build.prop   build identification
META-INF/sakura/manifest      required payloads, sizes, sha256, destinations
```

## What the installer does, in order

1. **Device check** — aborts unless the device reports `sakura`
   (`ro.product.device`) and the vendor SDK reads `28`
   (`ro.vendor.build.version.sdk`). Wrong device or unestablished vendor
   compatibility stops the install before anything is touched.
2. **Source detection** — uses the zip path recovery passes as an argument;
   if none, it looks only in recovery temp locations
   (`/data/local/tmp`, `/data/obb`, `/data/cache`, `/cache`, `/tmp`,
   `/mnt/otg`). The method is taken from `SAKURA_SOURCE_METHOD`, else from
   `/proc/mounts` (a path under a vfat/exfat/ntfs/msdos mount is USB OTG,
   otherwise ADB Sideload). No fixed OTG mount path, no `/sdcard`, and paths
   with spaces are handled by quoting.
3. **ZIP validation** — all required entries must be present in the archive:
   `images/rootfs.img.gz`, `images/android-rootfs.img`,
   `partitions/boot.img`, `device_sakura.tar.xz`,
   `META-INF/sakura/build.prop`, `META-INF/sakura/manifest`.
4. **Data checks** — `/data` must exist (or be mountable), be mounted,
   be ext4, and be writable. The installer never formats, repartitions or
   wipes `/data`, and never touches vendor/system/modem/persist/firmware/
   recovery partitions.
5. **Manifest checks** — `META-INF/sakura/manifest` is read and every entry
   must have the expected destination, mode (`gunzip`, `copy`, `boot`,
   `integrated`) and size/sha256. Destinations are validated against the
   canonical `/data/...` paths recorded by the build.
6. **Storage check** — needed: rootfs (4 GiB) + GSI (609 MiB) + build
   prop + 1 GiB headroom. Aborts below it.
7. **Payload staging** — every payload is extracted to a staging area and
   checked against the manifest size and sha256:
   * `images/rootfs.img.gz` -> gunzip -> `rootfs.img` (4 GiB),
   * `images/android-rootfs.img` -> copy,
   * `partitions/boot.img` -> `boot.img` (staged only, never installed
     into `/data`),
   * `device_sakura.tar.xz` -> `integrated` (already inside the rootfs),
   * `META-INF/sakura/build.prop` -> copy.
8. **Install** — the three `/data` files are moved into place:
   `/data/rootfs.img`, `/data/android-rootfs.img`,
   `/data/sakura-ubuntu-touch-build.prop`.
9. **Verification** — each installed file is re-checked against the
   manifest (exact size and sha256).
10. **Boot image validation** — the staged boot image must start with
    `ANDROID!` and fit the boot partition.
11. **Boot backup** — the current boot partition is dumped to
    `/data/sakura-ut-backup/boot-before-install.img`, verified
    byte-for-byte against the partition, and described by
    `/data/sakura-ut-backup/boot-before-install.meta`
    (`device=sakura`, timestamp, `original_boot_size`, `sha256`,
    `verified=yes`). The backup is written **after** the `/data`
    install is complete and verified.
12. **Boot flash** — the Halium boot image is written to the boot
    partition, `sync`ed, then read back and compared byte-for-byte
    with the image; the read-back must start with `ANDROID!`.
13. **Success/failure** — a failure at any step aborts before the boot
    partition is modified; the staging area is removed on exit.

The mandatory order is: device -> source -> zip -> data mount/fs/writable
-> storage -> payload validation -> install payloads -> verify /data ->
boot validation -> backup -> flash boot last -> boot read-back verify.

## Environment overrides (used by the mock test harness)

* `SAKURA_DATA_DIR` - fake `/data` directory
* `SAKURA_BOOT_PART` - fake boot partition file
* `SAKURA_BOOT_PART_SIZE` - fake boot partition size in bytes
* `SAKURA_GETPROP` - fake `getprop` (device/vendor SDK checks)
* `SAKURA_SOURCE_METHOD` - force OTG/ADB Sideload
* `SAKURA_TESTING` - skip the real ext4 mount/filesystem check

## Requirements on the recovery side

* OrangeFox or TWRP for sakura (any recovery with `unzip`, `gzip`, `dd`,
  `getprop`, `sha256sum`)
* `/data` mounted, ext4, not encrypted (or decrypted by the recovery)
* ~5,728 MiB free in `/data` (4 GiB rootfs + 609 MiB GSI + 1 GiB
  headroom), on top of the zip file itself; computed from the zip's
  manifest
* vendor SDK 28 (Halium 9 / Android 9 requirement)

`device_sakura.tar.xz` is packaged but nothing in this install path
extracts it: it is integrated into `rootfs.img` at build time.

## Editing

Keep the script POSIX `sh` (`#!/sbin/sh`): recoveries ship busybox/toybox
ash, not bash. There is no `set -e` on purpose - every risky step has an
explicit `|| die "..."`, so the log says which step failed instead of
dying silently.
