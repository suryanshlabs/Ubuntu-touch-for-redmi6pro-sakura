# Porting log

Chronological record of what was decided, built, broken and fixed. Newest entry first.
Status legend: **[done]** verified in this repository · **[open]** needs hardware/build
time · **[blocked]** needs something outside the repository.

---

## 2026-12-06 — whole-device audit: no Bluetooth transport, a touch-permission regression, zram dead

**[done]** The port was audited subsystem by subsystem against the artifacts it actually
builds (`boot.img` kernel config and DTBs, `rootfs.img` via `debugfs`, the device tarball)
instead of against configuration files. Three defects were reproduced and fixed; the full
matrix, evidence and limitations are in `docs/HARDWARE_AUDIT.md`, and
`scripts/verify-device-hardware.sh` now enforces all of it in CI.

**1. The shipped kernel had no Bluetooth transport at all.** `# CONFIG_BT_HCIVHCI is not
set` and `# CONFIG_BT_LE is not set`, while the rootfs enables `bluebinder.service`, which
needs `/dev/vhci` to proxy the Android Bluetooth HAL to BlueZ. `CONFIG_BT_HCIUART` is off
too, so there was no alternative path. `device/halium.config` now pins `BT_HCIVHCI` and the
host-side profiles (`BT_LE`, `BT_RFCOMM`, `BT_RFCOMM_TTY`, `BT_BNEP`, `BT_HIDP`), and both
`verify-kernel-config.sh` and `verify-device-hardware.sh` assert them. **[open]** the kernel
in the current artifact predates this, so Bluetooth stays dead until the next CI build.

**2. `70-sakura.rules` took the touchscreen away from `phablet`.** It reassigned
`/dev/input/event*` to `GROUP="input"`, a group that exists in the rootfs with no members,
overriding `65-android.rules`' `android_input` (which `phablet` is in). Input devices are
not `uaccess`-tagged, so that is the access path. Fixed, and the checker now fails on any
rule that names an empty group. The dead `SUBSYSTEM=="fpc1020"` rule was replaced by a
`goodix_fp` rule (the FPC driver creates no device node).

**3. zram never started.** The stock `zram-touch.service` has
`Requisite=android-lxc-config.service`, which does not exist in the image (the unit is
`lxc-android-config.service`), so the start job failed on 3 GB of RAM. A systemd drop-in in
`device/overlay` resets the name without touching the unit's logic.

**Verification.** `verify-device-hardware.sh`: 0 problems / 1 warning (SELinux still
permissive) against the fixed tree and a rootfs rebuilt with the overlay;
`verify-gpu-stack.sh`: 0 warnings; `verify-kernel-config.sh`: 39/39 on the fixed config and
the expected 2 failures on the pre-fix one (negative control); installer mock suite 98/98
unchanged. The zip was rebuilt locally with the patched rootfs and its embedded
`images/rootfs.img.gz` is byte-identical to the image whose rules and drop-in were read
back with `debugfs`.

**Deliberately not changed:** no DRM/freedreno, no swap, no governor change, no removal of
`lpm_levels.sleep_disabled=1`, no SELinux enforcing — each needs device measurements or a
policy, and each is written up in `docs/HARDWARE_AUDIT.md` §4.

**[open]** Nothing is WORKING: the phone has never booted this port. Every remaining claim
is in `docs/DEVICE_TEST_CHECKLIST.md`.

---

## 2026-11-26 (latest) — kernel, tarball and rootfs image all build

Run `45882123129` reached and passed the two steps that had never run before:

* **kernel + boot image + device tarball: success** in 12.5 minutes with clang, and the
  GCC fallback step was skipped, so the `overlay/` fix closed that failure for good
* **rootfs image: built** — 4.0 GiB ext4 image, gzipped to 930 MiB with pigz

The step was still reported as failed, with `##[error]Process completed with exit code 1`
after the script's own `==> rootfs image ready` line. Cause: bash takes the exit status of
the last command run in an EXIT trap as the script's exit status, and the cleanup helper
ended in `[ -n "$XDIR" ] && rm -rf "$XDIR"`, which is status 1 when the loop-mount path was
used (so `XDIR` stays empty). The build had succeeded; the cleanup lied about it.

**Fix:** the cleanup function now ends in `return 0` with `|| true` on every command. The
same trap pattern in the installer got the same treatment, where it could have turned a
good install into "Installation aborted".

**[open]** Still unproven: `scripts/build-zip.sh`, the artifact upload and the release.

---

## 2026-11-26 — the kernel builds; the device tarball did not

Run `45879071056` on the fixed tree got much further: **the kernel compiled and linked
successfully with clang 9 in 13 minutes** (`Image.gz-dtb` + all modules), so the toolchain
fix above was correct. It then stopped in the upstream `build-tarball-mainline.sh`:

```
+ cp -av 'overlay/*' /home/runner/work/.../workdir/tmp/
cp: cannot stat 'overlay/*': No such file or directory
##[error]Process completed with exit code 1.
```

That script copies `overlay/*` into the device tarball **unconditionally**, with `set -e`.
Every UBports port tree therefore has an `overlay/` directory; this repository only had
`device/overlay/` (the rootfs overlay), so the glob matched nothing and `cp` failed.

The GCC fallback step then re-ran the whole kernel build with GCC 4.9 and hit the same
step, which is why the job log shows two identical failures.

**Fix:** `overlay/README.md`. It is deliberately at the top level of `overlay/`, because
`build-tarball-mainline.sh` only packs `partitions/` and `system/` into the tarball, so the
file explains itself and never reaches the phone. `scripts/preflight.sh` now also fails
fast if `overlay/` is missing or empty.

**Also fixed:** the kernel object directory lives in `workdir/downloads`, which is cached
between CI runs. After a clang failure the fallback rebuilds it with GCC, so the cache can
hold GCC objects while the next run builds with clang — and a compiler change is not a make
dependency, so nothing would notice. `build.sh` now records the toolchain in
`workdir/downloads/.sakura-toolchain` and wipes `KERNEL_OBJ` when it does not match.

**[open]** Next run: rootfs image, zip and release were never reached. They are the only
steps still unproven.

---

## 2026-11-26 (later) — first CI run diagnosed and fixed

The first GitHub Actions run (`45790705219`, commit `3da14af`) failed after 8 minutes,
inside the kernel build. That log is the source of everything below.

**[done] The failure.** `make` stopped at `prepare-compiler-check`:

```
+ make O=.../KERNEL_OBJ CC=clang -j4
arch/arm64/Makefile:27: ld does not support --fix-cortex-a53-843419; kernel may be susceptible to erratum
  CHK     include/config/kernel.release
Cannot use CONFIG_CC_STACKPROTECTOR_STRONG: -fstack-protector-strong not supported by compiler
make[1]: *** [Makefile:1232: prepare-compiler-check] Error 1
```

Two related causes, both from one wrong value:

1. `deviceinfo_kernel_arch="arm64"` made the build tools derive
   `CROSS_COMPILE=arm64-linux-android-` and `CLANG_TRIPLE=arm64-linux-gnu-`.
   The prebuilt toolchains only have `aarch64-linux-android-*` and
   `aarch64-linux-gnu-*`, so `ld` fell back to the host x86 linker (that is the
   `--fix-cortex-a53-843419` warning) and every `cc-option` test failed, which is what
   the stack-protector error actually reports.
2. The kernel Makefile turns `CLANG_TRIPLE` into `--target=$(notdir $(CLANG_TRIPLE:%-=%))`,
   so `arm64-linux-gnu-` became `--target=arm64-linux-gnu`, which is not a valid clang
   triple.

**Fix:** `deviceinfo_arch="aarch64"` and `deviceinfo_kernel_arch="aarch64"`. This is also
what the working Halium 10 Xiaomi port `KrutosVIP/halium_device_xiaomi_olivelite` uses.

**[done] Four more bugs found by reading the upstream scripts before spending another run:**

* `make-bootimage.sh` *always* passes `--os_version`/`--os_patch_level` to `mkbootimg.py`.
  With those keys empty, argparse swallows the next flag and dies with
  `argument --os_version: expected one argument`. `deviceinfo` now sets
  `deviceinfo_bootimg_os_version="10"` and `deviceinfo_bootimg_os_patch_level="2021-07-01"`
  (the vendor security patch from `BoardConfig.mk`).
* `deviceinfo_bootimg_partition_size` makes `make-bootimage.sh` run
  `avbtool add_hash_footer` on boot.img, which wants a signing key this port does not have.
  The key is gone; `scripts/build-zip.sh` pads boot.img to the 64 MiB partition with
  `truncate` instead (verified: exactly 67108864 bytes in the zip).
* The Halium 10 GSI artifact keeps its image at
  `system/var/lib/lxc/android/android-rootfs.img`, not at the top of the tarball. The old
  `find -maxdepth 2` never saw it, so the zip step would have aborted with
  "no android-rootfs.img/system.img inside". The search is now unbounded and the image is
  hoisted to `images/android-rootfs.img`.
* The installer unpacked the ~2 GiB payload into `/tmp`. On this phone `/tmp` is a tmpfs of
  a few hundred MiB, so the install would always fail with "No space left on device".
  It now unpacks into `/data/sakura-ut-install` and cleans up afterwards.

**[done] Fixes for things that would have produced a bad or unusable image:**

* `make-rootfs-image.sh` used to run `resize2fs -M`, shrinking the filesystem to its
  minimum. That leaves a phone with literally zero free space inside the rootfs. The image
  keeps its 4 GiB size (≈1.6 GiB free) and `e2fsck` replaces the shrink.
* The image is now populated with `mkfs.ext4 -d` if a loop mount is not permitted, so the
  step does not depend on host capabilities, and compression uses `pigz` when present.
* The kernel cmdline now matches `BoardConfigCommon.mk` exactly
  (`lpm_levels.sleep_disabled=1`, `loop.max_part=16`) instead of a partial copy, plus
  `console=tty0` and `androidboot.selinux=permissive`.
* `CONFIG_ANDROID_BINDERFS` was dropped from `device/halium.config`: this 4.9 tree has no
  `drivers/android/binderfs.c`, so the symbol does not exist and was being silently
  dropped. Halium 10 works with the binder devices the defconfig already sets.
* `scripts/prepare-kernel-config.sh` was not idempotent (one extra blank line per run, so
  it grew on every build). It now truncates from its own marker; three consecutive runs
  produce byte-identical line counts (verified).

**[done] Making the next failure cheap:**

* `scripts/preflight.sh` (new) validates every `deviceinfo` key the tools require, the
  arch value, that the kernel repo/branch resolves, that the three download URLs answer,
  and `sh -n`/`bash -n` on every script. It runs in seconds as the first CI step, so a
  config typo no longer costs an hour-long kernel build.
* The workflow runs the clang build with `continue-on-error`, and on failure retries the
  same build with the GCC 4.9 prebuilts (`KERNEL_GCC=1 ./build.sh`), which patches
  `deviceinfo` for the run and restores it. The 4.9 msm tree definitely builds with GCC.
* The 4-minute "free up disk space" step was removed: the runner reports 109 GB free.

**[open] Next.** With the toolchain fixed, the remaining unknowns are the ones only a build
and a phone can answer: whether the kernel compiles clean with clang 9, whether boot header
v0 and the offsets are right for this bootloader, and then everything in the bring-up list.

---

## 2026-11-26 — project skeleton, CI pipeline, flashable zip design

**[done]** Research pass over the UBports and Halium documentation, the six reference trees
in the request, and one existing flashable-zip port (`itswill00/tanzanite-ubuntu-touch`).
Findings are in `RESEARCH.md`; the short version:

* no existing Ubuntu Touch port for `sakura` — this is a new port
* Halium 10.0 (Android 10 / LineageOS 17.1) is the only base with a maintained kernel tree
  *and* a matching generic arm64 GSI
* sakura's system partition is 3.0 GiB, so a system-as-root install cannot hold the 24.04
  rootfs; the port installs to `/data` (dual-boot), which is also what makes the zip safe

**[done]** Repository layout, `deviceinfo`, kernel config fragment, build wrapper.

**[done]** Build pipeline: `./build.sh` (kernel + boot image), `scripts/fetch-prebuilts.sh`
(rootfs + GSI), `scripts/make-rootfs-image.sh` (ext4 rootfs + overlay),
`scripts/build-zip.sh` (zip). Wired into `.github/workflows/build.yml` with artifact upload
and tag-triggered GitHub Release, plus a `.gitlab-ci.yml` for the UBports shared pipeline.

**[done]** Recovery installer (`installer/META-INF/com/google/android/update-binary`):
device check, `/data` check, free-space check, boot backup, `dd` of `boot.img`, gunzip of
the rootfs image, GSI copy, and a rollback message. Written to be re-runnable.

**[open]** Device-info values that could not be verified without the phone:

* `deviceinfo_bootimg_header_version="0"` — inferred from Android 8.1 launch + LineageOS
  `BoardConfig.mk` which sets no header version. If the phone bootloops at the logo,
  rebuild with `"1"` or `"2"`.
* `deviceinfo_kernel_cmdline` — stock LineageOS 17.1 cmdline plus `console=tty0` and
  `androidboot.selinux=permissive`. Unpack the stock `boot.img` with `unpack_bootimg.py`
  and compare before trusting it.

**[open]** Toolchain: `deviceinfo_kernel_clang_compile="true"` follows LineageOS 17.1,
which builds this kernel with clang. The GCC fallback in the workflow covers the case
where clang 9 cannot build the tree.

**[open]** `mahajant99/kernel_xiaomi_msm8953` must keep
`arch/arm64/configs/sakura_defconfig` on branch `lineage-17.1` (verified reachable on
2026-11-26). If the branch disappears, the fallbacks are
`geopd/kernel_xiaomi_sakura` (branch `sapphire`) or the LineageOS 17.1 `msm8953` common
kernel.

---

## Backlog (next steps, in order)

1. Get a green workflow run: `boot.img` + `device_sakura.tar.xz` + `rootfs.img` +
   `dist/*.zip`. **(this is the gate: nothing else matters until it builds)**
2. Flash `boot.img` on a phone that already runs an Android 10 base with `/data` unencrypted
   ext4, and confirm `adb devices` works from the initramfs (kernel + binder + USB).
3. Full install with the zip, confirm `/data/rootfs.img` boots into Lomiri.
4. Bring-up order, one item per flash: display/touch -> Wi-Fi -> audio -> telephony ->
   Bluetooth -> camera -> fingerprint -> sensors.
5. Per-feature device overlays go into `device/overlay/system/`; kernel-side fixes into
   `device/halium.config` or a patch applied by `scripts/prepare-kernel-config.sh`.
6. When everything works: switch SELinux to enforcing, remove `androidboot.selinux=permissive`,
   and open a merge request to `ubports/installer-configs` for a `sakura.yml`.

---

## 2026-11-27 — push divergence cleared, build re-triggered

**[done]** Diagnosed why CI would not re-trigger. Two trigger commits existed with the same
parent: `bcb3e9d` ("trigger: rebuild from scratch") on the remote
`freebuff/07cc3f02731395fc0c4c55a0` branch and `df447f1` ("second workflow trigger")
locally. They differed only in the placeholder `.workflow_trigger*` files, but a
non-fast-forward push is rejected, so nothing reached GitHub and no run started. The branch
has been rebuilt as a clean fast-forward on top of `main` (`baaaf94`), and the placeholder
trigger files are gone — a normal commit is now the trigger.

**[done]** `./scripts/preflight.sh` re-run on this tree: deviceinfo keys, kernel repository,
all three download URLs (206/200/206), `overlay/`, and every script's syntax pass.

**[done]** Local build state carried over: `out/rootfs.img` (4 GiB ext4) and
`out/rootfs.img.gz` (~4.2 MiB) already produced by `scripts/make-rootfs-image.sh` with the
loop-mount fallback.

**[done]** The pipeline is green end to end. Run `45884507357` on `baaaf94` completed all
16 steps, including `scripts/build-zip.sh`, and published the `continuous-build` prerelease
carrying `sakura-ut24.04-halium10-v0.1.0-20261126-baaaf94.zip` (1,197,970,970 bytes), its
`.sha256` and its `.buildinfo`, alongside the `sakura-boot-*` and `ubuntu-touch-sakura-*`
workflow artifacts. `out/boot.img` and `out/device_sakura.tar.xz` are produced on the runner,
which is where `build.sh` gets the root it needs.

**[open]** Nothing has been flashed on hardware yet, so backlog item 1 is done and items 2-6
(initramfs bring-up, full install, per-feature bring-up) are the remaining work.

---

## 2026-11-27 — `rootfs_bytes` wrapped to 0 in the published manifest

**[bug]** The first release's `.buildinfo` carries `rootfs_bytes 0`. `make-rootfs-image.sh`
prefers `pigz`, and pigz writes gzip's 32-bit ISIZE field as 0 for any stream of 4 GiB or
more — which is exactly the default image size. `gzip -l` therefore reported 0,
`build-zip.sh` copied it straight into `build.prop`, and the installer only substituted its
default when the key was *empty*, not when it was zero. A manifest of `0` makes the `/data`
free-space check ask for ~2 GiB instead of ~5 GiB, so an install with 3 GiB free would flash
`boot.img`, fill `/data` while writing the rootfs and abort halfway — a bootloop into a
Halium kernel with no rootfs behind it.

**[done]** `build-zip.sh` takes the size from `out/rootfs.img` when it still exists (it does
in CI, because the compression step keeps the plain image), falls back to the gzip trailer,
and finally counts decompressed bytes with `pigz`/`gzip`. A size that is still 0 is now a
hard failure instead of a silently wrong manifest. The installer treats an empty,
non-numeric or zero value as unknown and uses 4 GiB, so zips built before this fix are also
checked correctly.

**[done]** Verified with a synthetic payload (1 MiB boot image, 4 MiB Android image, real
4 GiB rootfs) through `./scripts/build-zip.sh`: the zip's `build.prop` and the `.buildinfo`
both read `rootfs_bytes 4294967296`, and the installer's requirement becomes 6292256 KiB.
The byte-counting branch was exercised but not to completion inside this 5-minute sandbox
cap — it is a safety net, not the path CI takes.

---

## 2026-11-27 — the installer never read its own manifest

**[bug]** `update-binary` unpacked with `unzip -d "$WORK"`, which places the manifest at
`$WORK/META-INF/sakura/build.prop`, but read it from `$WORK/meta/META-INF/sakura/build.prop`.
The `sed` always came back empty, so the `/data` space check silently used defaults and
`/data/sakura-ubuntu-touch-build.prop` was never written. The check also sat *after* the
unpack, so a too-full `/data` failed during unpacking instead of being refused up front.

**[done]** The manifest is now read straight out of the zip with `unzip -p` before anything is
unpacked; the space check runs first, an unreadable `df` is reported instead of aborting, and
the build.prop copy uses the path `unzip` really creates. Verified by running the installer's
own block against a freshly built zip: `rootfs_bytes` and `android_rootfs_bytes` parse out of
the archive and the requirement is computed from them.

**[done]** Audited the real release asset with HTTP range requests instead of a 1.2 GiB
download. Entries: `partitions/boot.img` 15,403,091 stored / 67,108,864 uncompressed (exactly
the 64 MiB boot partition), `images/rootfs.img.gz` 974,286,541 (stored), 
`images/android-rootfs.img` 192,824,216 / 537,280,512, `device_sakura.tar.xz` 15,288,177,
`META-INF/sakura/build.prop` 257. Zip total 1,197,807,377 bytes. Nothing is written to the
3.0 GiB system partition: the installer touches only `boot` and files under `/data`, so the
system-image size limit does not apply to this zip.

**[done]** Added a boot-partition size guard: the installer reads the size of the real block
device behind `/dev/block/by-name/boot` and refuses to write the padded 64 MiB image if the
partition is smaller, instead of running `dd` past the end into the next partition. An
unreadable size is reported and the write goes ahead, as before.

### Single-boot, not dual-boot — wording corrected

The docs and the installer called the `/data` placement a "dual-boot" install. That was
wrong: the zip overwrites the `boot` partition with the Halium kernel and initramfs, so there
is no boot menu, Android never boots again, and the phone goes straight into Ubuntu Touch.
Only the rootfs *files* are stored in `/data`, because sakura's 3.0 GiB system partition has
no room for a 4 GiB image plus OTA headroom. `README.md`, `docs/INSTALL_ME.md` and the
installer's messages now say this plainly instead of implying a dual-boot setup.

---

### v0.1.0 - the final, single release

Pushed tag `v0.1.0` (commit `763c25d`) to make a proper versioned release, instead of the
rolling `prerelease` `continuous-build` that accumulated 15 zips including the old buggy
ones. Tagged builds are now published as real releases (`prerelease: false`), so GitHub
marks them "Latest".

New release: [Ubuntu Touch 24.04 for Redmi 6 Pro - v0.1.0](https://github.com/suryanshlabs/Ubuntu-touch-for-redmi6pro-sakura/releases/tag/v0.1.0)
(prerelease: false, marked Latest)

Assets: only the zip, its `.sha256`, and `.buildinfo`
(file name `sakura-ut24.04-halium10-v0.1.0-20261127-763c25d.zip`,
1,197,988,482 bytes, sha256 `c8c5825833bcd7876df2ee25c82d41435c5e4bf0baf217334b69a58927197041`).

Archive contents (verified by unzipping the downloaded file):
* `partitions/boot.img` = 67,108,864 bytes (exactly the 64 MiB boot partition)
* `images/rootfs.img.gz` = 974,467,043
* `images/android-rootfs.img` = 537,280,512
* `device_sakura.tar.xz` = 15,288,177
* `META-INF/sakura/build.prop` = 257

Workflow: workflow body now says the zip is a single-boot install (no dual-boot menu; Android
stops booting), lists prerequisites, and points to the rollback + `docs/INSTALL_ME.md`; the
`continuous-build` entry stays a pre-release.

---

### v0.1.1 - boot image no longer padded to 64 MiB

First hardware test of v0.1.0 stopped at the boot step: the installer refused to write
`partitions/boot.img` because the image was larger than the boot partition reported by the
phone ("size limit"). Cause: `scripts/build-zip.sh` padded the ~20 MB Halium boot image up to
`BOARD_BOOTIMAGE_PARTITION_SIZE` (67,108,864 bytes / 64 MiB) with `truncate`, on the assumption
that every sakura unit exposes a full 64 MiB boot partition. Real units can expose a smaller
one, and a padded image then cannot be written at all.

**[fixed]** The padding is gone: the zip now carries the real boot image. 64 MiB is only used
as an upper bound (the build fails if the real image somehow exceeds it), and the recovery
installer still checks the actual block-device size before `dd` and refuses with both byte
counts if it does not fit. Trailing bytes left over from the previous, larger boot image are
harmless: the bootloader reads the image by the sizes in its header, and the build no longer
writes them.

Also: `META-INF/sakura/build.prop` reports the real `sakura.build.bootimg_bytes` (it used to
report the padded 64 MiB), and `docs/INSTALL_ME.md`, `docs/BUILD_ME.md`, `deviceinfo` and
`RESEARCH.md` describe the unpadded image.

New release: [Ubuntu Touch 24.04 for Redmi 6 Pro - v0.1.1](https://github.com/suryanshlabs/Ubuntu-touch-for-redmi6pro-sakura/releases/tag/v0.1.1)
(prerelease: false, marked Latest), tag `v0.1.1` on commit `2a0c50a`, workflow run
46110551730 green.

Asset `sakura-ut24.04-halium10-v0.1.1-20261128-2a0c50a.zip`, 1,198,036,157 bytes,
sha256 `ef998524dce92eb9f6daef62ea6b54646d06d33094bdeba4405cbfa8540a31ff`
(downloaded and checked with `sha256sum -c`). Contents:

* `partitions/boot.img` = **15,917,056 bytes** (15.2 MB, unpadded; v0.1.0 had 67,108,864)
  — `file` reports "Android bootimg, kernel, ramdisk, page size: 2048"
* `images/rootfs.img.gz` = 974,564,817
* `images/android-rootfs.img` = 537,280,512
* `device_sakura.tar.xz` = 15,293,020
* `META-INF/sakura/build.prop` = 518 (`bootimg_bytes=15917056`, `rootfs_bytes=4294967296`)

The 15.2 MB image fits a 16, 32 or 64 MiB boot partition, so the size failure cannot recur.

---

### v0.1.2 - installer writes the images straight out of the zip

Second hardware test (v0.1.1 zip) got past the boot step, then stopped somewhere in the middle
of the on-screen log with a large error. The log line itself was not captured, so the cause
had to be found by reading the installer.

**[bug]** `update-binary` unpacked `images/rootfs.img.gz` and `images/android-rootfs.img` into
`/data/sakura-ut-install` first and then wrote `/data/rootfs.img` and `/data/android-rootfs.img`
from those copies. Peak use of `/data` was therefore rootfs (4 GiB) + GSI (0.5 GiB) + the
unpacked copies (1.5 GB) - about 1.5 GB more than the space check demanded (it required 6 GiB).
A phone whose `/data` has between 6 and 7.5 GB free passed the check and then died partway
through the 4 GiB write, which recovery shows as one very long `No space left on device` /
`gzip: unexpected end of file` line.

**[fixed]** Nothing is staged any more: `rootfs.img.gz` is piped through `gzip -dc` from the
zip into `/data/rootfs.img`, and `android-rootfs.img` is streamed out of the zip into place, so
both images are written once (~4.5 GiB peak). The space check now asks for exactly that plus
1 GiB of headroom and reports both numbers, and the resulting files are size-checked against
the manifest after writing, so a short write is caught instead of silently leaving a corrupt
image behind.

**[fixed]** Failures are no longer silent. Every `dd`, `gzip` and `unzip` error is captured and
quoted in the abort message, `/data` is write-tested before anything is written, both big
entries are checked to exist in the zip up front, and the entire install log is saved to
`/sdcard/sakura-ut-install.log` (shown in the last lines of the recovery output), so the next
failed flash can be diagnosed from the file instead of a photograph of the screen.

Simulated end-to-end against a stand-in zip (small rootfs/GSI, fake boot partition): boot image
written and verified with `cmp`, rootfs and GSI written at exactly the manifest sizes, work
directory removed on exit, exit status 0. With a truncated `rootfs.img.gz` the install aborts
with `Failed to write /data/rootfs.img: gzip: stdin: unexpected end of file`, removes the
partial image and exits 1.

New release: [Ubuntu Touch 24.04 for Redmi 6 Pro - v0.1.2](https://github.com/suryanshlabs/Ubuntu-touch-for-redmi6pro-sakura/releases/tag/v0.1.2)
(prerelease: false, marked Latest), tag `v0.1.2` on commit `b4001da`, workflow run
46113542306 green.

Asset `sakura-ut24.04-halium10-v0.1.2-20261128-b4001da.zip`, 1,198,037,718 bytes,
sha256 `1f87a50b9c4e9d2dea5b78e9b2e90cc6db4058856f77b439b6f48f1e87121c1a` (downloaded and
checked). Contents unchanged apart from the installer: `partitions/boot.img` 15,917,056 bytes,
`images/rootfs.img.gz` 974,566,137, `images/android-rootfs.img` 537,280,512,
`META-INF/sakura/build.prop` with `version=0.1.2`, `rootfs_bytes=4294967296`,
`android_rootfs_bytes=537280512`.

---

### v0.1.4 - the kernel config was fine; the way we read it was not

**[corrected finding]** The v0.1.3 section of this log claimed every release shipped a kernel
compiled from the stock LineageOS defconfig, without `CONFIG_DEVTMPFS` and friends, and that
this is why the phone stops on the MI logo. **That claim was wrong.** The evidence for it came
from `scripts/extract-ikconfig` run against a released `boot.img`, which reads the config blob
the kernel embeds for `/proc/config.gz` - and this vendor tree's `kernel/Makefile` reads:

```
$(obj)/config_data.gz: arch/arm64/configs/sakura-perf_defconfig FORCE
```

That is a different defconfig from the one the build uses (`sakura_defconfig`). The blob is
therefore always `sakura-perf_defconfig`, in every build, no matter what was compiled. Every
"missing option" reading in this log was an artefact of that one line.

What the released kernels actually contain:

* `CONFIG_DEVTMPFS` and `CONFIG_OVERLAY_FS` code is present in v0.1.2's kernel payload: the
  strings `devtmpfs: initialized`, `devtmpfs: error mounting` and `overlayfs: missing
  'lowerdir'` (each defined in exactly one source file, `drivers/base/devtmpfs.c` and
  `fs/overlayfs/super.c`) sit at byte offset 22,139,506 of the decompressed `Image`, the same
  offset as in the v0.1.4 build;
* appending `device/halium.config` to `arch/arm64/configs/sakura_defconfig` really does set
  those symbols: `make O=<dir> ARCH=arm64 sakura_defconfig` on the untouched defconfig yields
  `# CONFIG_DEVTMPFS is not set`, and with the fragment appended the same command yields
  `CONFIG_DEVTMPFS=y CONFIG_DEVTMPFS_MOUNT=y CONFIG_USER_NS=y CONFIG_MEMCG=y CONFIG_SYSVIPC=y`
  (`scripts/kconfig/confdata.c` keeps the last assignment for a symbol);
* so the fragment that the build already appended was in effect, and the kernel could mount
  devtmpfs and overlayfs from the very first release.

Consequence for the port: **the MI-logo hang is not a kernel-configuration problem.** It happens
before the initramfs can report anything, and the cause is still unknown - the kernel is not
excluded, but it is not missing the Halium options.

**[fixed]** `scripts/prepare-kernel-config.sh` now points `kernel/Makefile`'s `config_data.gz`
at `$(KCONFIG_CONFIG)`, so the packaged kernel embeds the config it was really built with. From
this release on, `/proc/config.gz` on the device and `scripts/extract-ikconfig` on a released
`boot.img` both show the truth, and the build fails if that patch cannot be applied.

**[fixed]** `scripts/prepare-kernel-config.sh` also keeps the explicit defconfig merge: it
removes every earlier assignment of a symbol the fragment sets, appends the fragment, and
asserts one assignment per symbol with the fragment's value.

**[fixed]** `scripts/verify-kernel-config.sh` now accepts `include/generated/autoconf.h` - the
header every translation unit is compiled against - as well as a `.config` or a kernel image.
`build.sh` checks the 25 required options three ways and refuses to package the zip unless all
of them pass:

* `include/generated/autoconf.h` (what the compiler used),
* `devtmpfs_init` and `ovl_fill_super` present in the symbol table of `vmlinux`,
* the config embedded in the final `Image.gz-dtb`, which is authoritative again thanks to the
  `config_data.gz` fix above.

**[fixed]** `build.sh` deletes a cached `KERNEL_OBJ` before every build, and the CI cache no
longer stores it, so a stale object directory cannot carry an old config into a release.

**[fixed]** `deviceinfo_kernel_cmdline` used `earlycon=msm_hsl_uart,0x78af000`, a driver that
does not exist in this tree (`drivers/tty/serial/msm_serial.c` declares
`OF_EARLYCON_DECLARE(msm_serial_dm, "qcom,msm-uartdm", ...)`), so the option was silently
dead. It is now `earlycon=msm_serial_dm,0x78af000`.

**[fixed]** The workflow marked any `v*` tag as a stable release. Tags with a suffix
(`v0.1.4-beta`) now publish as pre-releases and do not take GitHub's "Latest" marker.

**Release `v0.1.4-beta`** (prerelease, commit `bea537e`, run 47410822968): kernel step recompiled
from scratch (2,673 objects), `autoconf.h` and the `vmlinux` symbol check passed, and the config
inside the packaged `Image.gz-dtb` is now the real one. Verified after download:

| | |
| --- | --- |
| asset | `sakura-ut24.04-halium10-v0.1.4-20261204-bea537e.zip` (1,198,002,807 bytes) |
| sha256 | `ac0fb3fa10c93a0b53d52e95167ee970cde0a4dc28f6cf97bba453ab41839ad6` (matches the published `.sha256`) |
| `partitions/boot.img` | 15,917,056 bytes, header v0, pagesize 2048, kernel payload 11,805,030 bytes |
| embedded config | `scripts/extract-ikconfig` on the decompressed `Image` gives 4,977 lines with `CONFIG_DEVTMPFS=y`, `CONFIG_DEVTMPFS_MOUNT=y`, `CONFIG_OVERLAY_FS=y`, `CONFIG_USER_NS=y`, `CONFIG_MEMCG=y`, `CONFIG_CGROUP_DEVICE=y`, `CONFIG_VETH=y`, `CONFIG_SYSVIPC=y`, `CONFIG_IPC_NS=y`, `CONFIG_PID_NS=y` |
| verifier | `scripts/verify-kernel-config.sh` on that config: all 25 checks passed |

Earlier releases reported 4,891 lines from the same tool - that was `sakura-perf_defconfig`, the
file `kernel/Makefile` had hardcoded. The kernel payload also changed size (11,805,886 -> 11,805,030
bytes), which is the first release whose boot image differs from the v0.1.2 one for a real reason.
(`v0.1.3-beta`) now publish as pre-releases and do not take GitHub's "Latest" marker.

Still open, and not fixed by a config option:

* `/data` must be ext4 and unencrypted - the Halium 10 initramfs cannot open an FBE volume;
* the **vendor** partition must carry Android 10 blobs. The test phone runs EvolutionX
  (Android 15); if its vendor partition is not the Android 10 one, the Halium 10 GSI cannot
  link against the vendor HALs even with a correct kernel. Check before the next flash:
  `adb shell getprop ro.vendor.build.version.release` (expect `10`).
* nothing here has been booted on hardware yet.

### v0.1.5 - auditing the boot chain instead of the kernel config

v0.1.4 proved the kernel *configuration* was right. That was never the same thing as the
kernel being able to boot a Linux userspace on this phone, so this release stops looking at
config options and walks the boot chain end to end: bootloader -> kernel -> Halium initramfs
-> `/data/rootfs.img` -> Lomiri.

**What was checked and cleared first**, so the fixes below are not guesses:

* **Kernel config** - `autoconf.h`, `vmlinux` symbols and the embedded image config all
  agree, and `scripts/verify-kernel-config.sh` passes all 25 checks on the shipped v0.1.4
  boot image. Not the problem (v0.1.4 section above).
* **Appended device tree** - the suspicion that a clean build produces `Image.gz-dtb`
  without any DTB (`arch/arm64/boot/Makefile` resolves `DTB_OBJS` with a parse-time
  `$(shell find)`, so a first build could concatenate only `Image.gz`) does **not** apply to
  the released image. Checked the v0.1.4 `out/boot.img` from run 47410822968: gzip member is
  33,935,872 bytes of `Image` followed by 567,493 bytes of two valid DTBs
  (`msm8953-qrd-sku3-sakura` with `qcom,board-id = <0x1000b 0>` and `...-daisy`). The
  bootloader gets a matching device tree.
* **Initramfs and rootfs layout** - the shipped ramdisk is the stock
  `initrd.img-touch-arm64` (4,106,247 bytes, byte-identical to the download), and
  `scripts/halium`'s `identify_file_layout`/`identify_android_image` look exactly where
  `installer/.../update-binary` writes (`/data/rootfs.img`, `/data/android-rootfs.img`).
  Layout matches.
* **Install/logging path** - the installer writes both images and the manifest, streams from
  the zip, and syncs. No defect found.

**Root cause 1 - the kernel had no console, so the Halium hand-off could not happen.**

`sakura_defconfig` contains `# CONFIG_VT is not set` (an Android kernel does not need virtual
terminals), and `device/halium.config` never turned it on. With VT disabled:

* `console=tty0` in `deviceinfo_kernel_cmdline` names a device the kernel does not have. No
  framebuffer console exists either (`FRAMEBUFFER_CONSOLE` depends on `VT`), so the panel
  keeps showing whatever the bootloader drew - precisely the "stuck on the MI logo" report,
  even if the kernel is alive and working.
* `/dev/console` (5:1) has no tty driver behind it. `tty_lookup_driver()` in
  `drivers/tty/tty_io.c` handles that device by calling `console_device()`; the only
  registered console is the earlycon, which is flagged `CON_BOOT` and has no `.device`
  callback, so `console_device()` returns NULL and `open()` fails with `ENODEV`.
* The Halium initramfs ends with
  `exec run-init ${drop_caps} ${rootmnt} ${init} <${rootmnt}/dev/console >${rootmnt}/dev/console 2>&1`.
  That redirect cannot be opened in this state, so the hand-off to the real `/sbin/init`
  never runs, the script falls through to its own `panic`, and `panic` cannot even open
  `tty1`. Cost of that failure mode: a phone that sits on the logo and produces no log
  anywhere, which is exactly what every release did.

**Fixed:** `device/halium.config` now sets `CONFIG_VT`, `CONFIG_VT_CONSOLE`,
`CONFIG_FRAMEBUFFER_CONSOLE`, `FRAMEBUFFER_CONSOLE_DETECT_PRIMARY` and `FONT_8x16`, and
`scripts/verify-kernel-config.sh` refuses a build without them (28 checks now). A side
effect that matters for bring-up: the kernel and initramfs messages are visible on the
panel from now on, and the initramfs' panic shell can actually open.

**Root cause 2 - the wrong Halium generation for this device's vendor partition.**

The zip shipped the Halium 10 arm64 GSI. Unpacked, its `android-rootfs.img` reports
`ro.build.version.sdk=29` / `ro.build.version.release=10`. sakura's last official firmware is
MIUI V12.0.4.0.PDMMIXM, which is **Android 9 / SDK 28** - there is no Android 10 vendor for
this device. Halium's own rule is that the generation follows the vendor partition
(`docs.halium.org`, "Get Halium source": Android 10 -> `halium-10.0`, Android 9 ->
`halium-9.0`), and a SDK 29 system image cannot link against SDK 28 vendor HALs. The one
public, verified working sakura port (`gitlab.com/xiaomi-redmi-6-pro/xiaomi-sakura`, boots
into Lomiri) is **Halium 9 + generic GSI, Android 9 vendor, `/data/rootfs.img` +
`/data/android-rootfs.img`** - the same install layout this port uses.

**Fixed:** `deviceinfo_halium_version="9"`, the GSI comes from the `halium-9.0` CI job, the
packaged name is `...-halium9-...`, and the docs/release notes say Android 9 firmware is
required. The 24.04 rootfs stays `ubuntu-touch-android9plus-rootfs-arm64.tar.gz`, which is
the correct rootfs for Android 9+.

**Also aligned with the stock boot image** (from the working port's `deviceinfo`, which
documents its values as taken from the stock `boot.img`):

| key | v0.1.4 | v0.1.5 |
| --- | --- | --- |
| `deviceinfo_flash_offset_second` | `0x00000000` | `0x00f00000` |
| `deviceinfo_bootimg_os_version` / patch | `10` / `2021-07-01` | `9` / `2020-09-01` |
| cmdline | no `firmware_class.path` | `firmware_class.path=/vendor/firmware_mnt/image` |
| cmdline `loop.max_part` | `16` | `7` |

The `second_offset` row is bookkeeping only, and the v0.1.5 build proved it: the header it
produced still has `second_addr = 0`. The `mkbootimg` fork this tooling uses only writes
`second_addr` when a second-stage image is supplied, and a Halium boot image has none
(`second_size = 0`). Setting the offset neither helps nor hurts - a header-v0 image with no
second stage is expected to carry 0 there. The `firmware_class.path` change does matter:
without it the kernel cannot load `adreno`, `wcnss` and friends from the vendor partition
even after userspace starts.

**Diagnostics added, because this device gives us nothing to look at:**

* `scripts/patch-kernel-dts.sh` appends a `ramoops@9ff00000` node to the sakura `.dts`. The
  vendor tree already reserves that 1 MiB (`pstore_reserve_mem` in
  `arch/arm64/boot/dts/qcom/sakura/sakura-general.dtsi`) but nothing consumed it, so
  `CONFIG_PSTORE=y` + `CONFIG_PSTORE_RAM=y` had no backing device and `/sys/fs/pstore` was
  always empty. Kernel console, dmesg and pmsg now survive a crash or reboot.
* `ramdisk-overlay/scripts/local-bottom/sakura-pstore` copies those records to
  `/data/pstore-logs` at the end of the initramfs' `mountroot()`, the first point where
  `/data` is mounted. The next boot therefore leaves the previous boot's kernel log in a
  place TWRP/OrangeFox can read: see `docs/BOOT_LOG_COLLECTION.md`.
* The overlay lives at the **port root**, because that is where the tools look: the build
  scripts resolve `$HERE` from the current directory, and `build.sh` runs them from the port
  root, so `make-bootimage.sh` merges `./ramdisk-overlay`, not `<build-tools>/ramdisk-overlay`.
  `build.sh` refuses to build if the directory is missing.

**What is still not known:** whether one of these two defects is *the* thing that stopped
your particular boot, and where exactly it stopped. Both independently prevent a UI from
appearing, and both are fixed here, but that is a conclusion about the artifacts, not about
your phone. No hardware was available for this release and nothing is claimed to boot. The
next failure - if there is one - will be visible on the panel and retrievable from
`/data/pstore-logs`; `docs/BOOT_LOG_COLLECTION.md` has the exact commands.

### v0.1.6 - what the v0.1.5-beta boot image actually contained

v0.1.5-beta (commit `af43d1a`, run 47482810680, artifact 15917447414) was audited after it
was built, and two things in it were wrong:

* **The ramdisk was the untouched stock one.** `boot.img` carried exactly 4,106,247 bytes of
  ramdisk - byte for byte the downloaded `initrd.img-touch-arm64` - so the pstore hook was
  not in it. Cause: v0.1.5 copied `device/ramdisk-overlay` into the build-tools checkout, but
  `make-bootimage.sh` looks for `$HERE/ramdisk-overlay` where `$HERE` is the directory the
  tools were invoked from, i.e. the port root. The log line "Installed the initramfs overlay"
  referred to a directory nothing reads. Fixed by moving the overlay to `ramdisk-overlay/` at
  the port root; `build.sh` now fails if it is absent.
* **`scripts/verify-bootimg.py` is new**, and it is what caught the above: it parses the
  header, the cmdline, the appended DTBs, the embedded `IKCFG` config and the ramdisk, and
  exits non-zero if the ramdisk does not contain `scripts/local-bottom/sakura-pstore`.

The kernel half of v0.1.5-beta was correct and is unchanged: `Image` carries
`CONFIG_VT=y`, `CONFIG_VT_CONSOLE=y`, `CONFIG_FRAMEBUFFER_CONSOLE=y` in its embedded config,
and both appended DTBs are present, with the sakura one carrying the `ramoops` node.

**Where the Halium 9 GSI comes from.** UBports' Jenkins no longer builds generic
`halium-9.0` images - the folder now lists only `halium-10.0`, `-11`, `-12`, `-13`, `-14`
and `-16`, so the URL this port used for Halium 10 has no Halium 9 equivalent (verified:
`halium-9.0` under `generic_arm64` returns 404). The GSI is therefore the long-standing
community mirror of the ubports Halium 9 image,
`https://mirrors.lolinet.com/firmware/halium/ubport/system.img` (551,903,440 bytes,
sha256 `a1fb957433eba8f5fe59ac46c3dc8edc1c6f43e90b272035b455499d05f11899`), which identifies
itself as `halium/lineage_ubport/ubport:9/PQ3A.190801.002/76:userdebug/test-keys`,
`ro.build.version.sdk=28`, with `init.halium.rc` present. The checksum is pinned in
`scripts/fetch-prebuilts.sh`, so a changed file fails the build instead of shipping.

That image is an **Android sparse image**, not a mountable ext4 image: the kernel cannot
loop-mount it, and the Halium initramfs mounts `/data/android-rootfs.img` with
`mount -o loop`. `scripts/build-zip.sh` now detects the sparse magic (`0xED26FF3A`), expands
it with `simg2img` and refuses to package unless the result carries the ext superblock magic
(`0x53EF` at offset 1080). Verified locally on the pinned download: sparse header says
638,222,336 bytes in 15 chunks, and the expanded image is `Linux rev 1.0 ext2 filesystem
data ... (extents)` with the ext magic in place.

### v0.1.7 - pre-flash audit of the v0.1.6-beta package

The v0.1.6-beta release asset was audited entry by entry (range requests against the GitHub
asset, not the tree), and three real defects were found and fixed. **No image inside the zip
was wrong** - boot.img, rootfs and the Android GSI all verified - so the fixes below change
the installer and the ramdisk hook only.

**1. The pstore hook could never save anything.** `sakura-pstore` tested
`[ -d /sys/fs/pstore ]` and then listed it. pstore is a separate pseudo-filesystem: sysfs
creates the directory when the kernel registers pstore, but nothing in the initramfs mounts
it, so the directory exists and is always empty. A scan of all 348 entries in the shipped
ramdisk found no `mount -t pstore` anywhere. The hook now mounts pstore first, saves into a
per-boot `pstore-logs/boot-N/` directory (so a later healthy boot cannot overwrite the
failure log), writes `latest`, and `scripts/verify-bootimg.py` now rejects a hook without
the mount.

**2. The installer replaced `boot` before it wrote the images.** A rootfs or GSI write that
failed (out of space, corrupt zip, recovery killed) left Android's boot image already gone.
A failed boot backup was a warning, not an error, and nothing was read back after the
`dd`. Now the order is: verify the zip entry and boot header, resolve and size-check the
boot partition, write `/data/rootfs.img`, write `/data/android-rootfs.img`, then back up
`boot` (fatal if the dump fails or is short, and synced), then flash it and read the first
block back. Every failure before the last two steps leaves Android bootable. The two image
size checks are now exact (`-ne`, not `-lt`), and `unzip`'s exit status in the streaming
pipelines is captured instead of being lost.

**3. The boot-image verifier accepted the wrong DTB.** The image carries two appended DTBs:
sakura (`qcom,board-id = <0x1000b 0x0>`, ramoops present) and daisy (`<0x1000b 0x9>`, no
ramoops). Both contain the string "sakura", so the old check could not tell them apart. The
verifier now parses each FDT, requires a DTB with sakura's exact board-id and a `ramoops`
node, requires the DTB region to be fully consumed, and parses the ramdisk's cpio archives
(including the overlay archive that follows the first `TRAILER`). `scripts/test_verify_bootimg.py`
builds 13 synthetic boot images and checks that each specific corruption is rejected.

**Corrected claim.** `sakura_defconfig` at this kernel commit already has `CONFIG_VT=y`; the
earlier "VT is off" reading came from the embedded `/proc/config.gz`, which this tree
hard-codes to `sakura-perf_defconfig` (that one does disable VT). The fragment keeps the
options explicit, and `prepare-kernel-config.sh` already repoints the embedded config at the
real `.config`.

**Artifact facts re-verified for v0.1.6-beta:** GSI mirror sha256
`a1fb9574…f11899` matches the pin; the packaged `android-rootfs.img` is byte-identical
(`11163edb…4b1b37`) to the raw expansion of that sparse image and reports
`ro.build.version.sdk=28` / `ro.build.version.release=9`; `rootfs.img.gz` passes `gzip -t`
and expands to exactly 4,294,967,296 bytes of ext4 without `metadata_csum`/`64bit`;
`boot.img` is 16,140,288 bytes with header v0, 2048-byte pages, stock load addresses, the
sakura DTB and an executable hook.

**[open]** Still no hardware: whether the kernel reaches the initramfs, and the panel/UART
behaviour, can only be answered by a real phone. The build after this entry needs its own CI
run before it can be flashed.
