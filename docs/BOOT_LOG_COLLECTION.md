# Collecting a boot log from a sakura that does not boot

This port has not booted on hardware yet. The phone stops on the Xiaomi MI logo, which is
drawn by the bootloader and stays on the panel whenever nothing else takes over the display.
That tells us nothing about *where* the boot stopped, so the next step is always the same:
get a kernel log off the device.

There are three routes, in order of how little they cost you.

---

## Route 1 — the screen (no PC, no cable)

v0.1.5 enables `CONFIG_VT` and the framebuffer console, which the vendor defconfig disabled.
The kernel and the Halium initramfs now print to the panel from the moment the framebuffer
driver probes, and the initramfs' own `panic()` opens a shell on `tty1`, so:

1. Flash the zip and reboot to system.
2. Watch the screen for the first 2 minutes.
3. If text appears, **photograph the last screenful**. The last lines name the failing step
   (a missing partition, a failed loop mount, a panic reason). Send that photo.

If the panel still shows only the MI logo after ~2 minutes, the kernel died before the
framebuffer came up (or never started). Go to route 2.

---

## Route 2 — `/data/pstore-logs` from recovery (best real log, needs TWRP/OrangeFox)

v0.1.5 instantiates the pstore/ramoops region that the sakura device tree already reserves
(`pstore_reserve_mem` at `0x9ff00000`, 1 MiB) and never used. The kernel now keeps its
console output, `dmesg` and pmsg there across a crash or reboot, and a small initramfs hook
copies those records to `/data/pstore-logs` on the next boot.

That means: **boot once (it fails), then boot once more.** The second boot writes the first
boot's log into `/data/pstore-logs`, because the kernel reaches the initramfs even when
userspace never starts. If the second boot also never gets that far, nothing is written —
in that case the region still holds the log, but only a kernel with the same ramoops node
can read it (route 3).

Collect it:

```bash
# In TWRP/OrangeFox: Advanced -> Terminal, or from a PC:
adb shell
mount /data                      # enter your PIN/pattern if recovery asks for it
ls -l /data/pstore-logs/
cat /data/pstore-logs/boot-info.txt
cat /data/pstore-logs/dmesg-ramoops-*        > /sdcard/pstore-dmesg.txt
cat /data/pstore-logs/console-ramoops-*      > /sdcard/pstore-console.txt
cat /data/pstore-logs/pmsg-ramoops-*         > /sdcard/pstore-pmsg.txt 2>/dev/null
sync
```

Then pull the files to a PC and attach them:

```bash
adb pull /sdcard/pstore-dmesg.txt
adb pull /sdcard/pstore-console.txt
adb pull /sdcard/pstore-pmsg.txt
```

If `/data/pstore-logs` does not exist, the log is not available by this route; say so and
use the installer log below as the next best evidence.

### Also worth grabbing while you are in recovery

The installer writes its own log, which proves what was actually written to the phone:

```bash
cat /data/media/0/sakura-ut-install.log
ls -l /data/rootfs.img /data/android-rootfs.img /data/sakura-ubuntu-touch-build.prop
cat /data/sakura-ubuntu-touch-build.prop
```

`rootfs.img` should be 4,294,967,296 bytes, `android-rootfs.img` 638,222,336 bytes (the
Halium 9 GSI), and the build property should name the version you flashed
(`sakura.build.halium=halium9` for v0.1.6-beta). A short or missing image is a different
bug from a kernel that does not start.

---

## Route 3 — UART (only if routes 1 and 2 give nothing)

The kernel cmdline already carries `earlycon=msm_serial_dm,0x78af000`, so if the MSM8953
debug UART is brought out, the kernel prints before anything else exists. On sakura the
test points are on the mainboard and are **not** exposed; this needs the back cover off and
a 1.8 V USB-UART adapter wired to TX/GND (do not connect the adapter's VCC). Unless you have
already done board-level work on this phone, skip this route — it is listed so it is clear
what would be needed, not as a recommendation.

If you do have UART: 115200 8N1, capture from power-on for at least 60 seconds, and send the
whole capture. The last lines before it stops are the answer.

---

## What to send

* the last screenful photo (route 1), **and/or**
* `pstore-dmesg.txt` / `pstore-console.txt` (route 2), **and**
* `sakura-ut-install.log` and the output of `ls -l /data/rootfs.img` (route 2),

plus which build you flashed (`sakura.build.version` in
`/data/sakura-ubuntu-touch-build.prop`) and what the phone did (logo forever / reboot loop /
vibration / anything on screen).
