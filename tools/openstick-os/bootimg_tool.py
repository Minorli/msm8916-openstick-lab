#!/usr/bin/env python3
"""Inspect and repack Android boot.img (header v0) for MSM8916 OpenStick (lk2nd).

Zero external dependencies. Preserves load addresses, page size, and cmdline
from the device's original backed-up boot.img while swapping vmlinuz + DTB + initrd.
"""
import hashlib
import struct
import sys
from pathlib import Path

BOOT_MAGIC = b"ANDROID!"
HEADER_FMT = "<8s10I16s512s32s1024s"
HEADER_SIZE = struct.calcsize(HEADER_FMT)


def align(n: int, page: int) -> int:
    return ((n + page - 1) // page) * page


def parse_header(raw: bytes) -> dict:
    fields = struct.unpack(HEADER_FMT, raw[:HEADER_SIZE])
    magic = fields[0]
    if magic != BOOT_MAGIC:
        raise ValueError(f"Invalid boot magic: {magic!r}")
    return {
        "kernel_size": fields[1],
        "kernel_addr": fields[2],
        "ramdisk_size": fields[3],
        "ramdisk_addr": fields[4],
        "second_size": fields[5],
        "second_addr": fields[6],
        "tags_addr": fields[7],
        "page_size": fields[8],
        "header_version": fields[9],
        "os_version": fields[10],
        "name": fields[11].rstrip(b"\x00").decode("ascii", errors="replace"),
        "cmdline": fields[12].rstrip(b"\x00").decode("ascii", errors="replace"),
        "id": fields[13],
        "extra_cmdline": fields[14].rstrip(b"\x00").decode("ascii", errors="replace"),
    }


def extract_sections(raw: bytes, hdr: dict):
    ps = hdr["page_size"]
    k_off = ps
    k_end = k_off + hdr["kernel_size"]
    r_off = k_off + align(hdr["kernel_size"], ps)
    r_end = r_off + hdr["ramdisk_size"]
    s_off = r_off + align(hdr["ramdisk_size"], ps)
    s_end = s_off + hdr["second_size"]
    return raw[k_off:k_end], raw[r_off:r_end], raw[s_off:s_end]


def inspect_cmd(boot_path: str):
    raw = Path(boot_path).read_bytes()
    hdr = parse_header(raw)
    for k, v in hdr.items():
        if k == "id":
            print(f"{k:16s}: {v.hex()}")
        elif isinstance(v, int):
            print(f"{k:16s}: {v} (0x{v:08x})")
        else:
            print(f"{k:16s}: {v!r}")
    kernel, ramdisk, _ = extract_sections(raw, hdr)
    fdt_pos = kernel.rfind(b"\xd0\x0d\xfe\xed")
    print(f"kernel_magic    : {kernel[:8].hex()}")
    print(f"ramdisk_magic   : {ramdisk[:8].hex()}")
    print(f"appended_dtb_at : {fdt_pos} (dtb_len={len(kernel) - fdt_pos if fdt_pos >= 0 else 0})")


def extract_dtb_cmd(boot_path: str, out_dtb: str):
    raw = Path(boot_path).read_bytes()
    hdr = parse_header(raw)
    kernel, _, _ = extract_sections(raw, hdr)
    fdt_pos = kernel.rfind(b"\xd0\x0d\xfe\xed")
    if fdt_pos < 0:
        raise ValueError("No appended DTB found in boot.img")
    dtb = kernel[fdt_pos:]
    Path(out_dtb).write_bytes(dtb)
    print(f"Extracted DTB ({len(dtb)} bytes) -> {out_dtb}")


def repack_cmd(orig_boot: str, vmlinuz_path: str, dtb_path: str, ramdisk_path: str, out_boot: str, cmdline_override: str = ""):
    raw = Path(orig_boot).read_bytes()
    hdr = parse_header(raw)
    ps = hdr["page_size"]

    vmlinuz = Path(vmlinuz_path).read_bytes()
    dtb = Path(dtb_path).read_bytes()
    if dtb[:4] != b"\xd0\x0d\xfe\xed":
        raise ValueError("Invalid DTB magic (expected 0xd00dfeed)")
    kernel = vmlinuz + dtb

    if ramdisk_path == "ORIG":
        _, ramdisk, second = extract_sections(raw, hdr)
    elif ramdisk_path == "NONE":
        ramdisk, second = b"", b""
    else:
        ramdisk = Path(ramdisk_path).read_bytes()
        second = b""

    sha = hashlib.sha1()
    sha.update(kernel)
    sha.update(struct.pack("<I", len(kernel)))
    sha.update(ramdisk)
    sha.update(struct.pack("<I", len(ramdisk)))
    sha.update(second)
    sha.update(struct.pack("<I", len(second)))
    boot_id = sha.digest().ljust(32, b"\x00")

    cmdline = cmdline_override or hdr["cmdline"]
    name_bytes = hdr["name"].encode("ascii")[:16].ljust(16, b"\x00")
    cmd_bytes = cmdline.encode("ascii")[:512].ljust(512, b"\x00")
    extra_bytes = hdr["extra_cmdline"].encode("ascii")[:1024].ljust(1024, b"\x00")

    header_bytes = struct.pack(
        HEADER_FMT,
        BOOT_MAGIC,
        len(kernel),
        hdr["kernel_addr"],
        len(ramdisk),
        hdr["ramdisk_addr"],
        len(second),
        hdr["second_addr"],
        hdr["tags_addr"],
        ps,
        hdr["header_version"],
        hdr["os_version"],
        name_bytes,
        cmd_bytes,
        boot_id,
        extra_bytes,
    )
    out = bytearray()
    out += header_bytes.ljust(ps, b"\x00")
    out += kernel.ljust(align(len(kernel), ps), b"\x00")
    if ramdisk:
        out += ramdisk.ljust(align(len(ramdisk), ps), b"\x00")
    if second:
        out += second.ljust(align(len(second), ps), b"\x00")

    Path(out_boot).write_bytes(out)
    print(f"Wrote {out_boot}: {len(out)} bytes (kernel+dtb={len(kernel)}, ramdisk={len(ramdisk)}, cmdline={cmdline!r})")


def main():
    if len(sys.argv) < 3:
        raise SystemExit(
            "Usage:\n"
            "  bootimg_tool.py inspect <boot.img>\n"
            "  bootimg_tool.py extract-dtb <boot.img> <out.dtb>\n"
            "  bootimg_tool.py repack <orig_boot.img> <vmlinuz> <dtb> <initrd|ORIG|NONE> <out_boot.img> [cmdline]"
        )
    cmd = sys.argv[1]
    if cmd == "inspect":
        inspect_cmd(sys.argv[2])
    elif cmd == "extract-dtb":
        extract_dtb_cmd(sys.argv[2], sys.argv[3])
    elif cmd == "repack":
        cmdline_override = sys.argv[7] if len(sys.argv) > 7 else ""
        repack_cmd(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6], cmdline_override)
    else:
        raise SystemExit(f"Unknown command: {cmd}")


if __name__ == "__main__":
    main()
