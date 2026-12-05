#!/usr/bin/env python3
"""Structurally verify a sakura Halium boot.img produced by this repo.

This is a *structural* check of the file we are about to ship. It cannot prove the
image boots on hardware - only a real phone can - but it rejects every layout,
device-tree and ramdisk mistake that has actually shipped here before.

Checked:
  * Android boot header v0: magic, page size, non-zero payload sizes, that the
    header, kernel, ramdisk and second stage all fit inside the file, and the stock
    sakura load addresses (base 0x80000000, kernel 0x00008000, ramdisk 0x01000000,
    second 0x00f00000, tags 0x00000100).
  * cmdline: console=tty0 (the Halium hand-off opens /dev/console), earlycon with
    the UART that msm8953.dtsi actually defines, and the vendor firmware path.
  * the kernel payload is a complete gzip stream followed by appended DTBs, every
    DTB parses as a flattened device tree, the DTBs exactly fill the appended
    region, and at least one DTB carries sakura's own qcom,board-id
    (<0x1000b 0x0>, from msm8953-qrd-sku3-sakura.dts) with a ramoops node.
  * the embedded kernel config has VT / VT_CONSOLE / FRAMEBUFFER_CONSOLE and the
    pstore options the log capture depends on.
  * the ramdisk decompresses and its cpio archives (including archives that follow
    a TRAILER, which is how make-bootimage.sh appends the overlay) contain an
    executable scripts/local-bottom/sakura-pstore, an ORDER file that lists it, and
    a hook that mounts the pstore filesystem before reading it.

Usage: scripts/verify-bootimg.py <boot.img>
Exit: 0 = all structural checks passed, 1 = at least one failed, 2 = usage error.
"""
import gzip
import stat
import struct
import sys
import zlib

SAKURA_BOARD_ID = (0x1000B, 0x0)  # msm8953-qrd-sku3-sakura.dts
DAISY_BOARD_ID = (0x1000B, 0x9)   # msm8953-qrd-sku3-daisy.dts (same SoC, other device)
MSM8953_ID = 0x125
STOCK_LOAD_ADDRS = {
    "kernel": 0x80008000,
    "ramdisk": 0x81000000,
    "tags": 0x80000100,
}
VALID_PAGE_SIZES = (2048, 4096, 8192, 16384, 32768, 65536)
FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9
CPIO_MAGICS = (b"070701", b"070702")


class Bad(Exception):
    """A structural check failed."""


def page_align(n, page):
    return ((n + page - 1) // page) * page


# ---------------------------------------------------------------- boot header
def parse_header(data):
    if len(data) < 2048:
        raise Bad(f"file is only {len(data)} bytes, too small for a boot header")
    magic, ksize, kaddr, rsize, raddr, ssize, saddr, tags, pagesize, hver = \
        struct.unpack_from("<8sIIIIIIIII", data, 0)
    if magic != b"ANDROID!":
        raise Bad(f"bad boot magic {magic!r}, expected b'ANDROID!'")
    if hver != 0:
        raise Bad(f"header_version is {hver}, this port writes v0")
    if pagesize not in VALID_PAGE_SIZES:
        raise Bad(f"page size {pagesize} is not a power of two mkbootimg accepts")
    if ksize <= 0:
        raise Bad("kernel size is 0")
    if rsize <= 0:
        raise Bad("ramdisk size is 0")

    kernel_off = pagesize
    ramdisk_off = kernel_off + page_align(ksize, pagesize)
    second_off = ramdisk_off + page_align(rsize, pagesize)
    end = second_off + page_align(ssize, pagesize)
    if end > len(data):
        raise Bad(
            f"header describes {end} bytes but the file is {len(data)} bytes "
            f"(truncated image)")
    trailing = len(data) - end
    if trailing and data[end:end + 4] != struct.pack(">I", FDT_MAGIC):
        raise Bad(f"{trailing} unexpected trailing bytes after the ramdisk")

    cmdline = data[64:64 + 512].split(b"\0")[0].decode(errors="replace")
    return {
        "ksize": ksize, "rsize": rsize, "ssize": ssize,
        "kaddr": kaddr, "raddr": raddr, "saddr": saddr, "tags": tags,
        "pagesize": pagesize, "hver": hver, "cmdline": cmdline,
        "kernel_off": kernel_off, "ramdisk_off": ramdisk_off,
        "trailing": trailing,
    }


def check_cmdline(cmdline):
    media_type = "mmc" if "androidboot.bootdevice=7824900.sdhci" in cmdline else ""
    if not media_type:
        raise Bad("cmdline lacks androidboot.bootdevice=7824900.sdhci (the SDHCI controller)")
    needed = {
        "console=tty0": "the Halium initramfs opens /dev/console for the hand-off",
        "earlycon=msm_serial_dm,0x78af000":
            "msm_serial.c declares OF_EARLYCON_DECLARE(msm_serial_dm) and "
            "msm8953.dtsi puts blsp1_uart0 at 0x78af000",
        "firmware_class.path=/vendor/firmware_mnt/image":
            "vendor firmware lives on that mount on this device",
        "androidboot.hardware=qcom": "Android HAL selection",
        "androidboot.selinux=permissive": "bring-up only, but the image relies on it",
    }
    for token, why in needed.items():
        if token not in cmdline:
            raise Bad(f"cmdline is missing {token} ({why})")


# ---------------------------------------------------------------- device tree
def parse_fdt(blob):
    """Parse a flattened device tree. Returns root properties and ramoops paths."""
    if len(blob) < 40:
        raise Bad("DTB shorter than an FDT header")
    (magic, totalsize, off_struct, off_strings, off_rsv, version, last_comp,
     boot_cpuid, size_strings, size_struct) = struct.unpack_from(">10I", blob, 0)
    if magic != FDT_MAGIC:
        raise Bad(f"bad FDT magic {magic:#x}")
    if totalsize != len(blob):
        raise Bad(f"FDT totalsize {totalsize} != blob size {len(blob)}")
    if off_struct + size_struct > totalsize or off_strings + size_strings > totalsize:
        raise Bad("FDT block offsets run past the end of the blob")
    if version < 16:
        raise Bad(f"unsupported FDT version {version}")

    strings = blob[off_strings:off_strings + size_strings]
    p = off_struct
    end_struct = off_struct + size_struct
    path = []
    props = {}
    ramoops = []
    while p + 4 <= end_struct:
        tok, = struct.unpack_from(">I", blob, p)
        p += 4
        if tok == FDT_BEGIN_NODE:
            nul = blob.find(b"\0", p, end_struct)
            if nul < 0:
                raise Bad("unterminated node name in FDT")
            name = blob[p:nul].decode(errors="replace")
            p = (nul + 1 + 3) & ~3
            path.append(name)
        elif tok == FDT_END_NODE:
            if not path:
                raise Bad("FDT END_NODE with an empty node stack")
            path.pop()
        elif tok == FDT_PROP:
            if p + 8 > end_struct:
                raise Bad("truncated FDT property header")
            length, nameoff = struct.unpack_from(">II", blob, p)
            p += 8
            if p + length > end_struct or nameoff >= len(strings):
                raise Bad("FDT property runs past the structure block")
            value = blob[p:p + length]
            p = (p + length + 3) & ~3
            nul = strings.find(b"\0", nameoff)
            if nul < 0:
                raise Bad("unterminated FDT property name")
            pname = strings[nameoff:nul].decode(errors="replace")
            node = "/" + "/".join(path[1:]) if len(path) > 1 else "/"
            props.setdefault(node, {})[pname] = value
            if pname == "compatible" and b"ramoops" in value:
                ramoops.append(node)
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            break
        else:
            raise Bad(f"invalid FDT token {tok:#x}")
    else:
        raise Bad("FDT structure block ended without an END token")

    root = props.get("/", {})

    def words(name):
        raw = root.get(name)
        if not raw or len(raw) % 4:
            return ()
        return struct.unpack(f">{len(raw) // 4}I", raw)

    model = root.get("model", b"").rstrip(b"\0").decode(errors="replace")
    compatible = [c.decode() for c in root.get("compatible", b"").rstrip(b"\0").split(b"\0") if c]
    return {
        "model": model,
        "compatible": compatible,
        "board_id": words("qcom,board-id"),
        "msm_id": words("qcom,msm-id"),
        "ramoops": ramoops,
    }


def split_dtbs(blob):
    dtbs = []
    pos = 0
    while pos + 8 <= len(blob):
        if blob[pos:pos + 4] != struct.pack(">I", FDT_MAGIC):
            break
        size, = struct.unpack(">I", blob[pos + 4:pos + 8])
        if size < 40 or pos + size > len(blob):
            raise Bad(f"DTB at offset {pos} claims {size} bytes, past the end of the region")
        dtbs.append(blob[pos:pos + size])
        pos += size
    return dtbs, len(blob) - pos


# ---------------------------------------------------------------- ramdisk
def cpio_entries(data):
    """Parse newc cpio archives, including ones that follow a TRAILER.

    make-bootimage.sh appends the overlay as a second archive after zero padding,
    and the kernel's initramfs parser accepts that (init/initramfs.c: do_name sets
    Reset on TRAILER, and write_buffer starts again at the next '0'), so the hook
    only reaches the initramfs if it is in one of these archives.
    """
    entries = {}
    p = 0
    n = len(data)
    while p + 6 <= n:
        if data[p:p + 6] not in CPIO_MAGICS:
            nxt = data.find(b"070701", p)
            nxt2 = data.find(b"070702", p)
            candidates = [x for x in (nxt, nxt2) if x >= 0]
            if not candidates:
                break
            p = min(candidates)
            continue
        if p + 110 > n:
            raise Bad("truncated cpio header")
        hdr = data[p:p + 110]
        try:
            namesize = int(hdr[94:102], 16)
            filesize = int(hdr[54:62], 16)
            mode = int(hdr[14:22], 16)
        except ValueError:
            raise Bad("non-hex field in a cpio header")
        if namesize == 0 or p + 110 + namesize > n:
            raise Bad("cpio entry name runs past the end of the archive")
        name = data[p + 110:p + 110 + namesize - 1].decode(errors="replace")
        start = (p + 110 + namesize + 3) & ~3
        if start + filesize > n:
            raise Bad(f"cpio entry {name!r} runs past the end of the archive")
        if name != "TRAILER!!!":
            entries[name] = (mode, data[start:start + filesize])
        p = (start + filesize + 3) & ~3
    return entries


def check_ramdisk(entries):
    hook_path = "scripts/local-bottom/sakura-pstore"
    if "scripts/halium" not in entries:
        raise Bad("ramdisk has no scripts/halium: this is not a Halium initramfs")
    if hook_path not in entries:
        raise Bad(f"ramdisk has no {hook_path} (the overlay was not merged)")
    mode, body = entries[hook_path]
    if not stat.S_ISREG(mode) or not mode & 0o111:
        raise Bad(f"{hook_path} is mode {oct(mode)}, not an executable regular file")
    order = entries.get("scripts/local-bottom/ORDER")
    if not order:
        raise Bad("ramdisk has no scripts/local-bottom/ORDER")
    if b"sakura-pstore" not in order[1]:
        raise Bad("scripts/local-bottom/ORDER does not list sakura-pstore")
    if b"mount -t pstore" not in body:
        raise Bad(
            "the pstore hook never mounts the pstore filesystem; /sys/fs/pstore "
            "exists in sysfs but is empty, so no log would ever be saved")


# ---------------------------------------------------------------- kernel
REQUIRED_CONFIG = (
    "CONFIG_VT=y",
    "CONFIG_VT_CONSOLE=y",
    "CONFIG_FRAMEBUFFER_CONSOLE=y",
    "CONFIG_DEVTMPFS=y",
    "CONFIG_DEVTMPFS_MOUNT=y",
    "CONFIG_OVERLAY_FS=y",
    "CONFIG_PSTORE=y",
    "CONFIG_PSTORE_RAM=y",
    "CONFIG_PSTORE_CONSOLE=y",
)


def embedded_config(image):
    start = image.find(b"IKCFG_ST")
    if start < 0:
        return None
    end = image.find(b"IKCFG_ED", start + 8)
    if end < 0:
        raise Bad("IKCFG_ST without IKCFG_ED in the kernel image")
    try:
        return gzip.decompress(image[start + 8:end]).decode(errors="replace")
    except OSError as exc:
        raise Bad(f"embedded kernel config does not decompress: {exc}")


def main(path):
    data = open(path, "rb").read()
    print(f"boot.img          {len(data)} bytes")

    info = parse_header(data)
    print(f"header_version    {info['hver']}")
    print(f"pagesize          {info['pagesize']}")
    print(f"kernel            size={info['ksize']} addr={info['kaddr']:#010x}")
    print(f"ramdisk           size={info['rsize']} addr={info['raddr']:#010x}")
    print(f"second            size={info['ssize']} addr={info['saddr']:#010x}")
    print(f"tags                     addr={info['tags']:#010x}")

    if (info["kaddr"], info["raddr"], info["tags"]) != (
            STOCK_LOAD_ADDRS["kernel"], STOCK_LOAD_ADDRS["ramdisk"], STOCK_LOAD_ADDRS["tags"]):
        raise Bad("load addresses are not the stock sakura ones")
    if info["ssize"] and info["saddr"] == 0:
        raise Bad("a second stage is present but its load address is 0")

    print(f"cmdline           {info['cmdline']}")
    check_cmdline(info["cmdline"])

    kernel = data[info["kernel_off"]:info["kernel_off"] + info["ksize"]]
    z = zlib.decompressobj(16 + zlib.MAX_WBITS)
    image = z.decompress(kernel)
    if not z.eof:
        raise Bad("kernel gzip stream is truncated")
    if len(image) < 1024 * 1024:
        raise Bad(f"kernel decompressed to only {len(image)} bytes")
    dts = z.unused_data
    print(f"Image             {len(image)} bytes uncompressed")
    print(f"appended DTBs     {len(dts)} bytes")

    blobs, leftover = split_dtbs(dts)
    if not blobs:
        raise Bad("no appended DTB in the kernel payload")
    if leftover:
        raise Bad(f"{leftover} bytes after the last DTB are not a device tree")

    sakura_ok = False
    for n, blob in enumerate(blobs):
        info_dtb = parse_fdt(blob)
        board = info_dtb["board_id"]
        tag = "sakura" if board[:2] == SAKURA_BOARD_ID else (
            "daisy" if board[:2] == DAISY_BOARD_ID else "other")
        print(f"  DTB {n}: {len(blob)} bytes  board-id={tuple(hex(x) for x in board)} "
              f"msm-id={tuple(hex(x) for x in info_dtb['msm_id'])} "
              f"ramoops={'yes' if info_dtb['ramoops'] else 'NO'}  ({tag})")
        if info_dtb["msm_id"][:1] != (MSM8953_ID,):
            raise Bad(f"DTB {n} is built for msm-id {info_dtb['msm_id']}, not MSM8953 (0x125)")
        if board[:2] == SAKURA_BOARD_ID:
            if not info_dtb["ramoops"]:
                raise Bad(
                    "the sakura DTB (board-id 0x1000b 0x0) has no ramoops node: the "
                    "bootloader selects this DTB on a sakura, so pstore would be dead")
            if "MSM8953" not in info_dtb["model"]:
                raise Bad(f"sakura DTB model is {info_dtb['model']!r}, expected the MSM8953 QRD SKU3")
            sakura_ok = True
    if not sakura_ok:
        raise Bad(
            "no appended DTB matches sakura's qcom,board-id <0x1000b 0x0>; a DTB that "
            "merely mentions 'sakura' is not proof of compatibility")
    print("  note: the bootloader picks exactly one DTB by qcom,board-id/msm-id")

    cfg = embedded_config(image)
    if cfg is None:
        raise Bad("kernel carries no embedded config (CONFIG_IKCONFIG)")
    missing = [o for o in REQUIRED_CONFIG if o not in cfg.splitlines()]
    for opt in REQUIRED_CONFIG:
        print(f"  {'ok     ' if opt not in missing else 'MISSING'} {opt}")
    if missing:
        raise Bad(f"embedded config lacks {', '.join(missing)}")

    ramdisk = data[info["ramdisk_off"]:info["ramdisk_off"] + info["rsize"]]
    try:
        cpio = gzip.decompress(ramdisk)
    except OSError as exc:
        raise Bad(f"ramdisk does not decompress: {exc}")
    entries = cpio_entries(cpio)
    check_ramdisk(entries)
    print(f"ramdisk           {len(cpio)} bytes of cpio, {len(entries)} entries, "
          f"pstore hook executable and mounting pstore")

    print()
    print("boot.img: all structural checks passed")
    print("note: this validates the file layout only; it is not a hardware boot test.")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <boot.img>", file=sys.stderr)
        sys.exit(2)
    try:
        sys.exit(main(sys.argv[1]))
    except Bad as exc:
        print()
        print(f"FAIL {exc}")
        sys.exit(1)
    except OSError as exc:
        print(f"verify-bootimg: cannot read {sys.argv[1]}: {exc}", file=sys.stderr)
        sys.exit(2)
