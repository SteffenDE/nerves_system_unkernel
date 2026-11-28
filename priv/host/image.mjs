// Disk images for HTTP hosts: fwup output plus an unkernel prefetch header,
// and compact "extent" images for static hosting.
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { closeSync, fstatSync, openSync, readSync, rmSync, writeFileSync, writeSync } from "node:fs";

const EROFS_MAGIC = 0xe0f5e1e2;

/** Write a .fw file to a disk image with fwup's `complete` task. */
export function fwToImage(fw, image) {
  rmSync(image, { force: true });
  execFileSync("fwup", ["-a", "-q", "-d", image, "-i", fw, "-t", "complete"], {
    stdio: ["ignore", "inherit", "inherit"],
  });
}

/** Size in bytes of the erofs file system at `offset`, or 0 if there is none. */
function erofsSize(fd, offset) {
  const sb = Buffer.alloc(64);
  readSync(fd, sb, 0, sb.length, offset + 1024);
  if (sb.readUInt32LE(0) !== EROFS_MAGIC) return 0;
  const blkszbits = sb.readUInt8(12);
  const blocks = sb.readUInt32LE(36);
  return blocks * 2 ** blkszbits;
}

/**
 * Write unkernel's prefetch header into the MBR boot-code area.
 *
 * unkernel's HTTP disks read a 136-byte "KWDISTRO" header at offset 0 and
 * fetch the first `prefetch` bytes in one streaming request. On these
 * images offset 0 is the MBR boot code (bytes 0-445), which nothing runs,
 * so the header fits without touching the partition table. The prefetch
 * covers the MBR, the Nerves KV store and the erofs file system in
 * partition 1 (rootfs A). fwup rewrites the MBR on upgrades, which drops
 * the header; reads are then lazy again.
 *
 * Returns the prefetch size in bytes (0: no header written).
 */
export function writePrefetchHeader(image) {
  const fd = openSync(image, "r+");
  try {
    const size = fstatSync(fd).size;
    const mbr = Buffer.alloc(512);
    readSync(fd, mbr, 0, 512, 0);
    if (mbr.readUInt16LE(510) !== 0xaa55) throw new Error(`${image}: no MBR signature`);
    const used = mbr.subarray(0, 136).some((b) => b !== 0);
    if (used && mbr.toString("latin1", 0, 8) !== "KWDISTRO") {
      throw new Error(`${image}: the MBR boot-code area is in use; not overwriting it`);
    }
    const p1Start = mbr.readUInt32LE(446 + 8) * 512;
    const rootfs = erofsSize(fd, p1Start);
    if (!rootfs) return 0;
    const prefetch = Math.min(p1Start + rootfs, size);

    const h = Buffer.alloc(136);
    h.write("KWDISTRO", 0, "latin1");
    h.writeUInt32LE(1, 8); // version
    h.writeUInt32LE(136, 12); // header length
    h.writeBigUInt64LE(BigInt(size), 16);
    h.writeBigUInt64LE(BigInt(prefetch), 24);
    h.write("nerves", 32, "latin1"); // name, 32 bytes
    h.write("nerves-unkernel", 64, "latin1"); // image id, 64 bytes
    h.writeBigUInt64LE(0n, 128); // background: none
    writeSync(fd, h, 0, h.length, 0);
    return prefetch;
  } finally {
    closeSync(fd);
  }
}

export const EXTENT_BLOCK = 4096;

/**
 * Write a compact copy of a disk image for static hosting: `<out>.data`
 * holds the image's non-zero 4 KiB blocks in disk order, and `<out>.json`
 * says where they go:
 *
 *   { "format": "nerves-unkernel-extents", "version": 1,
 *     "size": <disk size>, "sha256": <of the .data file>,
 *     "extents": [[diskOffset, length], ...] }
 *
 * Extent i starts in the .data file at the sum of the lengths before it.
 * Everything outside the extents reads as zeros. A fwup image is mostly
 * empty partitions, so the .data file is about the size of the root file
 * system plus the kernel. Returns { size, dataSize }.
 */
export function packImage(image, out) {
  const fd = openSync(image, "r");
  const size = fstatSync(fd).size;
  const chunk = Buffer.alloc(16 * 1048576);
  const extents = [];
  const parts = [];
  const hash = createHash("sha256");
  let dataSize = 0;
  try {
    for (let pos = 0; pos < size; pos += chunk.length) {
      const n = readSync(fd, chunk, 0, Math.min(chunk.length, size - pos), pos);
      for (let off = 0; off < n; off += EXTENT_BLOCK) {
        const block = chunk.subarray(off, Math.min(off + EXTENT_BLOCK, n));
        if (block.every((b) => b === 0)) continue;
        const diskOff = pos + off;
        const last = extents.at(-1);
        if (last && last[0] + last[1] === diskOff) last[1] += block.length;
        else extents.push([diskOff, block.length]);
        const copy = Buffer.from(block);
        parts.push(copy);
        hash.update(copy);
        dataSize += copy.length;
      }
    }
  } finally {
    closeSync(fd);
  }
  writeFileSync(`${out}.data`, Buffer.concat(parts, dataSize));
  const index = { format: "nerves-unkernel-extents", version: 1, size, sha256: hash.digest("hex"), extents };
  writeFileSync(`${out}.json`, JSON.stringify(index) + "\n");
  return { size, dataSize };
}
