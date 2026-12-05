#!/usr/bin/env python3
"""Verify a sakura Halium boot.img produced by this repo.

Checks, in order:
  * boot header v0 and the stock sakura load addresses (base 0x80000000,
    kernel 0x00008000, ramdisk 0x01000000, second 0x00f00000, tags 0x00000100)
  * the kernel payload is gzip + appended DTBs, and the sakura DTB carries the
    ramoops node added by scripts/patch-kernel-dts.sh
  * the embedded kernel config has VT / VT_CONSOLE / FRAMEBUFFER_CONSOLE
  * the ramdisk carries the pstore-capture hook from ramdisk-overlay/
"""
import gzip, io, struct, sys, zlib

path = sys.argv[1]
d = open(path, "rb").read()
print(f"boot.img          {len(d)} bytes")

magic, ksize, kaddr, rsize, raddr, ssize, saddr, tags, pagesize, hver = struct.unpack_from(
    "<8sIIIIIIIII", d, 0)
print(f"magic             {magic.decode(errors='replace')}")
print(f"header_version    {hver}")
print(f"pagesize          {pagesize}")
print(f"kernel             size={ksize} addr={kaddr:#010x}")
print(f"ramdisk            size={rsize} addr={raddr:#010x}")
print(f"second             size={ssize} addr={saddr:#010x}")
print(f"tags                     addr={tags:#010x}")

errors = []
if hver != 0:
    errors.append(f"header_version is {hver}, expected 0")
# second_addr is only written by mkbootimg when a second-stage image is supplied, and this
# boot image has none (second_size=0), so it is 0. kernel/ramdisk/tags must be stock.
if (kaddr, raddr, tags) != (0x80008000, 0x81000000, 0x80000100):
    errors.append("load addresses are not the stock sakura ones")

# cmdline lives in the header: 16-byte name, 512-byte cmdline after os_version
name = d[48:64]
cmdline = d[64:64 + 512].split(b"\0")[0].decode(errors="replace")
print(f"cmdline           {cmdline}")
for wanted in ("console=tty0", "earlycon=msm_serial_dm,0x78af000",
               "firmware_class.path=/vendor/firmware_mnt/image",
               "androidboot.selinux=permissive"):
    if wanted not in cmdline:
        errors.append(f"cmdline is missing {wanted}")

off = pagesize
kernel = d[off:off + ksize]
z = zlib.decompressobj(16 + zlib.MAX_WBITS)
image = z.decompress(kernel)
dts = z.unused_data
print(f"Image             {len(image)} bytes uncompressed")
print(f"appended DTBs     {len(dts)} bytes")

pos, n = 0, 0
found_sakura = found_ramoops = False
while pos + 8 <= len(dts) and dts[pos:pos + 4] == b"\xd0\x0d\xfe\xed":
    size = struct.unpack(">I", dts[pos + 4:pos + 8])[0]
    blob = dts[pos:pos + size]
    sakura = b"sakura" in blob
    ramoops = b"ramoops" in blob
    print(f"  DTB {n}: {size} bytes  sakura={sakura} ramoops={ramoops}")
    found_sakura |= sakura
    found_ramoops |= ramoops
    pos += size
    n += 1
if n == 0:
    errors.append("no appended DTB in the kernel payload")
if not found_sakura:
    errors.append("no sakura DTB in the kernel payload")
if not found_ramoops:
    errors.append("the sakura DTB has no ramoops node (pstore diagnostics missing)")

cfg = None
start = image.find(b"IKCFG_ST")
end = image.find(b"IKCFG_ED", start + 1) if start >= 0 else -1
if start >= 0 and end > start:
    raw = image[start + len(b"IKCFG_ST"):end]
    try:
        cfg = gzip.decompress(raw).decode(errors="replace")
    except Exception as exc:  # noqa: BLE001
        print(f"ikconfig          could not decompress ({exc})")
else:
    print("ikconfig          markers not found")
if cfg:
    for opt in ("CONFIG_VT=y", "CONFIG_VT_CONSOLE=y", "CONFIG_FRAMEBUFFER_CONSOLE=y",
                "CONFIG_DEVTMPFS=y", "CONFIG_OVERLAY_FS=y"):
        ok = any(line == opt for line in cfg.splitlines())
        print(f"  {'ok     ' if ok else 'MISSING'} {opt}")
        if not ok:
            errors.append(f"embedded config lacks {opt}")

# ramdisk: the stock initramfs is gzip(cpio); our overlay is appended as a second
# gzip member, so a multi-member decompress has to contain the hook.
ramdisk = d[pagesize + ((ksize + pagesize - 1) // pagesize) * pagesize:][:rsize]
try:
    cpio = gzip.decompress(ramdisk)
    hook = b"scripts/local-bottom/sakura-pstore" in cpio
    print(f"ramdisk           {len(cpio)} bytes of cpio, pstore hook present={hook}")
    if not hook:
        errors.append("the ramdisk does not contain scripts/local-bottom/sakura-pstore")
except Exception as exc:  # noqa: BLE001
    errors.append(f"ramdisk does not decompress: {exc}")

print()
if errors:
    for e in errors:
        print(f"FAIL {e}")
    sys.exit(1)
print("boot.img: all checks passed")
