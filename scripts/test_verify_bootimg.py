#!/usr/bin/env python3
"""Structural tests for scripts/verify-bootimg.py.

These build synthetic boot images in a temporary directory - a real Android boot
header, real flattened device trees, real cpio archives - and assert that the
verifier accepts a correct one and rejects each specific corruption. They run
without a phone, a kernel tree or network access.

Usage: python3 scripts/test_verify_bootimg.py
"""
import gzip
import io
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
VERIFIER = os.path.join(HERE, "verify-bootimg.py")

PAGE = 2048
CMDLINE = (
    "androidboot.hardware=qcom msm_rtb.filter=0x237 ehci-hcd.park=3 "
    "lpm_levels.sleep_disabled=1 androidboot.bootdevice=7824900.sdhci "
    "earlycon=msm_serial_dm,0x78af000 firmware_class.path=/vendor/firmware_mnt/image "
    "androidboot.usbconfigfs=true loop.max_part=7 console=tty0 androidboot.selinux=permissive"
)
CONFIG = "\n".join([
    "CONFIG_VT=y",
    "CONFIG_VT_CONSOLE=y",
    "CONFIG_FRAMEBUFFER_CONSOLE=y",
    "CONFIG_DEVTMPFS=y",
    "CONFIG_DEVTMPFS_MOUNT=y",
    "CONFIG_OVERLAY_FS=y",
    "CONFIG_PSTORE=y",
    "CONFIG_PSTORE_RAM=y",
    "CONFIG_PSTORE_CONSOLE=y",
]) + "\n"

HOOK = (
    b"#!/bin/sh\n"
    b"mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true\n"
    b"cp -a /sys/fs/pstore/. \"${rootmnt}/userdata/pstore-logs\" 2>/dev/null || true\n"
    b"exit 0\n"
)


# ---------------------------------------------------------------- FDT builder
def fdt(properties, ramoops=True, board_id=(0x1000B, 0x0), msm_id=0x125):
    """Build a minimal, valid FDT with the root properties and an optional ramoops node."""
    strings = bytearray()
    offsets = {}

    def string(name):
        if name not in offsets:
            offsets[name] = len(strings)
            strings.extend(name.encode() + b"\0")
        return offsets[name]

    struct_block = bytearray()

    def token(value):
        struct_block.extend(struct.pack(">I", value))

    def begin(name):
        token(1)
        struct_block.extend(name.encode() + b"\0")
        while len(struct_block) % 4:
            struct_block.append(0)

    def end_node():
        token(2)

    def prop(name, value):
        token(3)
        struct_block.extend(struct.pack(">II", len(value), string(name)))
        struct_block.extend(value)
        while len(struct_block) % 4:
            struct_block.append(0)

    root = dict(properties)
    root["qcom,board-id"] = struct.pack(">2I", *board_id)
    root["qcom,msm-id"] = struct.pack(">2I", msm_id, 0x0)

    begin("")
    for name, value in root.items():
        prop(name, value)
    if ramoops:
        begin("ramoops@9ff00000")
        prop("compatible", b"ramoops\0")
        prop("reg", struct.pack(">4I", 0, 0x9FF00000, 0, 0x00100000))
        end_node()
    end_node()
    token(9)  # FDT_END

    off_rsv = 40
    off_struct = off_rsv + 16
    off_strings = off_struct + len(struct_block)
    header = struct.pack(
        ">10I", 0xD00DFEED, off_strings + len(strings), off_struct, off_strings,
        off_rsv, 17, 16, 0, len(strings), len(struct_block))
    return header + b"\0" * 16 + bytes(struct_block) + bytes(strings)


SAKURA_PROPS = {
    "model": b"Qualcomm Technologies, Inc. MSM8953 + PMI8950 QRD SKU3\0",
    "compatible": b"qcom,msm8953-qrd-sku3\0qcom,msm8953\0",
}
DAISY_PROPS = {
    "model": b"Qualcomm Technologies, Inc. MSM8953 + PMI8950 QRD SKU3\0",
    "compatible": b"qcom,msm8953-qrd-sku3\0qcom,msm8953\0",
}


# ---------------------------------------------------------------- cpio builder
def cpio(entries):
    out = bytearray()
    ino = 1
    for name, data, mode in entries:
        name_b = name.encode() + b"\0"
        hdr = b"070701"
        hdr += b"%08X" % ino
        hdr += b"%08X" % mode
        hdr += b"%08X" % 0 + b"%08X" % 0
        hdr += b"%08X" % 1
        hdr += b"%08X" % 0
        hdr += b"%08X" % len(data)
        hdr += b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0
        hdr += b"%08X" % len(name_b)
        hdr += b"%08X" % 0
        out.extend(hdr + name_b)
        while len(out) % 4:
            out.append(0)
        out.extend(data)
        while len(out) % 4:
            out.append(0)
        ino += 1
    name_b = b"TRAILER!!!\0"
    hdr = b"070701" + b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0
    hdr += b"%08X" % 1 + b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0
    hdr += b"%08X" % 0 + b"%08X" % 0 + b"%08X" % 0
    hdr += b"%08X" % len(name_b) + b"%08X" % 0
    out.extend(hdr + name_b)
    while len(out) % 4:
        out.append(0)
    return bytes(out)


BASE_ENTRIES = [("scripts", b"", 0o40755), ("scripts/halium", b"#!/bin/sh\n", 0o100644)]


def ramdisk(hook=HOOK, hook_mode=0o100755, order=b"sakura-pstore\n", with_overlay=True):
    entries = list(BASE_ENTRIES)
    if with_overlay:
        entries += [
            ("scripts/local-bottom", b"", 0o40755),
            ("scripts/local-bottom/ORDER", order, 0o100644),
            ("scripts/local-bottom/sakura-pstore", hook, hook_mode),
        ]
    # make-bootimage.sh appends the overlay as a second archive after padding,
    # which the kernel parses; the verifier must look past the first TRAILER.
    return gzip.compress(cpio(entries))


def kernel(dtbs, config=CONFIG, truncate=False):
    image = b"\x00" * 4096 + b"K" * (2 * 1024 * 1024)
    if config is not None:
        blob = gzip.compress(config.encode())
        image += b"IKCFG_ST" + blob + b"IKCFG_ED"
    packed = gzip.compress(image)
    if truncate:
        packed = packed[:len(packed) // 2]
    return packed + b"".join(dtbs)


def bootimg(ksize_payload, rsize_payload, cmdline=CMDLINE, hver=0,
            kaddr=0x80008000, raddr=0x81000000, tags=0x80000100):
    hdr = struct.pack(
        "<8sIIIIIIIII", b"ANDROID!", len(ksize_payload), kaddr,
        len(rsize_payload), raddr, 0, 0, tags, PAGE, hver)
    hdr += struct.pack("<I", 0)          # os_version: 44
    hdr += b"sakura\0".ljust(16, b"\0")  # name: 48
    hdr += cmdline.encode().ljust(512, b"\0")  # cmdline: 64
    out = hdr.ljust(PAGE, b"\0")
    out += ksize_payload + b"\0" * ((PAGE - len(ksize_payload) % PAGE) % PAGE)
    out += rsize_payload + b"\0" * ((PAGE - len(rsize_payload) % PAGE) % PAGE)
    return out


def run(data, tmp):
    path = os.path.join(tmp, "boot.img")
    with open(path, "wb") as fh:
        fh.write(data)
    proc = subprocess.run([sys.executable, VERIFIER, path],
                          capture_output=True, text=True)
    return proc.returncode, proc.stdout + proc.stderr


def main():
    tmp = tempfile.mkdtemp(prefix="sakura-bootimg-test.")
    good_dtbs = [fdt(SAKURA_PROPS), fdt(DAISY_PROPS, ramoops=False, board_id=(0x1000B, 0x9))]

    cases = []

    def case(name, expect_ok, data):
        cases.append((name, expect_ok, data))

    case("complete image with sakura + daisy DTBs", True,
         bootimg(kernel(good_dtbs), ramdisk()))
    case("header version 2", False,
         bootimg(kernel(good_dtbs), ramdisk(), hver=2))
    case("wrong kernel load address", False,
         bootimg(kernel(good_dtbs), ramdisk(), kaddr=0x80000000))
    case("cmdline without console=tty0", False,
         bootimg(kernel(good_dtbs), ramdisk(),
                  cmdline=CMDLINE.replace("console=tty0", "console=tty1")))
    case("ramdisk without the overlay", False,
         bootimg(kernel([fdt(SAKURA_PROPS)]), ramdisk(with_overlay=False)))
    case("hook not executable", False,
         bootimg(kernel(good_dtbs), ramdisk(hook_mode=0o100644)))
    case("hook that never mounts pstore", False,
         bootimg(kernel(good_dtbs), ramdisk(hook=HOOK.replace(b"mount -t pstore", b"true #"))))
    case("ORDER does not list the hook", False,
         bootimg(kernel(good_dtbs), ramdisk(order=b"other-script\n")))
    case("sakura DTB without ramoops", False,
         bootimg(kernel([fdt(SAKURA_PROPS, ramoops=False)]), ramdisk()))
    case("only the daisy DTB", False,
         bootimg(kernel([fdt(DAISY_PROPS, ramoops=False, board_id=(0x1000B, 0x9))]), ramdisk()))
    case("DTB for a different SoC", False,
         bootimg(kernel([fdt(SAKURA_PROPS, msm_id=0x126)]), ramdisk()))
    case("garbage after the last DTB", False,
         bootimg(kernel(good_dtbs) + b"not-a-dtb!!!", ramdisk()))
    case("truncated kernel gzip stream", False,
         bootimg(kernel(good_dtbs, truncate=True), ramdisk()))

    failed = 0
    for name, expect_ok, data in cases:
        rc, out = run(data, tmp)
        ok = (rc == 0) == expect_ok
        print(f"  {'ok  ' if ok else 'FAIL'} {name} (exit {rc}, expected "
              f"{'pass' if expect_ok else 'reject'})")
        if not ok:
            failed += 1
            for line in out.strip().splitlines()[-6:]:
                print(f"        {line}")

    print()
    if failed:
        print(f"test-verify-bootimg: {failed} case(s) failed")
        return 1
    print(f"test-verify-bootimg: all {len(cases)} cases passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
