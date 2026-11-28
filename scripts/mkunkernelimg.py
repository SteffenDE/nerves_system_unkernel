#!/usr/bin/env python3
# SPDX-FileCopyrightText: None
# SPDX-License-Identifier: CC0-1.0
"""Turn an unkernel kernel bundle into the image fwup writes to a kernel slot.

    mkunkernelimg.py unkernel.wasm unkernel.img [--wasm-out stripped.wasm]
                     [--kwbox-out kwbox]

Steps:

1. Drop the bundle's custom sections that a Nerves boot does not use:
   unkernel.initrd (the base initramfs), unkernel.datadisk (the data disk
   template) and unkernel.cmdline. The host boots with initrd: null and a
   command line from the Nerves KV store. Code and other sections stay.
2. gzip the result (mtime 0, so builds are reproducible).
3. Prefix a 32-byte header so the host loader knows the payload length:

     0  "NERVESKW"  magic
     8  u32 1       version
    12  u32 32      header length
    16  u64         payload length
    24  u32 1       flags (bit 0: payload is gzip)
    28  u32 0       reserved

All integers are little-endian.

--kwbox-out extracts unkernel's guest tool kwbox (a static aarch64 binary:
the guest agent `kwbox tty serve`, `kwbox vsock` and others) from the
bundle's base initramfs before it is dropped, so the tool always matches the
kernel.
"""
import argparse
import gzip
import io
import struct
import sys

DROP = {"unkernel.initrd", "unkernel.datadisk", "unkernel.cmdline"}


def leb128(buf, pos):
    result = shift = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        shift += 7
        if not b & 0x80:
            return result, pos


KWBOX_PATH = "kw/layer/usr/bin/kwbox"


def custom_section(wasm, wanted):
    pos = 8
    while pos < len(wasm):
        section_id = wasm[pos]
        size, body = leb128(wasm, pos + 1)
        if section_id == 0:
            name_len, name_pos = leb128(wasm, body)
            if wasm[name_pos:name_pos + name_len].decode("utf-8", "replace") == wanted:
                return wasm[name_pos + name_len:body + size]
        pos = body + size
    return None


def cpio_file(archive, wanted):
    """Return a file from a cpio archive in "newc" format."""
    if archive[:2] == b"\x1f\x8b":
        archive = gzip.decompress(archive)
    pos = 0
    while pos + 110 <= len(archive):
        if archive[pos:pos + 6] not in (b"070701", b"070702"):
            break
        field = lambda i: int(archive[pos + 6 + 8 * i:pos + 14 + 8 * i], 16)
        filesize, namesize = field(6), field(11)
        name_start = pos + 110
        name = archive[name_start:name_start + namesize - 1].decode()
        data_start = (name_start + namesize + 3) & ~3
        if name == "TRAILER!!!":
            break
        if name.lstrip("./") == wanted:
            return archive[data_start:data_start + filesize]
        pos = (data_start + filesize + 3) & ~3
    return None


def strip_sections(wasm):
    if wasm[:4] != b"\0asm":
        sys.exit("mkunkernelimg: input is not a wasm module")
    out = bytearray(wasm[:8])
    pos = 8
    dropped = []
    while pos < len(wasm):
        start = pos
        section_id = wasm[pos]
        size, body = leb128(wasm, pos + 1)
        end = body + size
        if section_id == 0:
            name_len, name_pos = leb128(wasm, body)
            name = wasm[name_pos:name_pos + name_len].decode("utf-8", "replace")
            if name in DROP:
                dropped.append((name, size))
                pos = end
                continue
        out += wasm[start:end]
        pos = end
    return bytes(out), dropped


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("output")
    ap.add_argument("--wasm-out", help="also write the stripped wasm here")
    ap.add_argument("--kwbox-out", help="extract kwbox from the bundle's initramfs here")
    args = ap.parse_args()

    with open(args.input, "rb") as f:
        wasm = f.read()
    if args.kwbox_out:
        initrd = custom_section(wasm, "unkernel.initrd")
        kwbox = initrd and cpio_file(initrd, KWBOX_PATH)
        if not kwbox:
            sys.exit(f"mkunkernelimg: no {KWBOX_PATH} in the bundle's unkernel.initrd")
        with open(args.kwbox_out, "wb") as f:
            f.write(kwbox)
        print(f"mkunkernelimg: extracted kwbox ({len(kwbox)} bytes)")
    stripped, dropped = strip_sections(wasm)
    for name, size in dropped:
        print(f"mkunkernelimg: dropped {name} ({size} bytes)")
    if args.wasm_out:
        with open(args.wasm_out, "wb") as f:
            f.write(stripped)

    buf = io.BytesIO()
    with gzip.GzipFile(fileobj=buf, mode="wb", compresslevel=9, mtime=0) as gz:
        gz.write(stripped)
    payload = buf.getvalue()
    header = b"NERVESKW" + struct.pack("<IIQII", 1, 32, len(payload), 1, 0)
    with open(args.output, "wb") as f:
        f.write(header + payload)
    print(f"mkunkernelimg: {len(wasm)} -> {len(stripped)} bytes, {len(payload)} gzipped")


if __name__ == "__main__":
    main()
