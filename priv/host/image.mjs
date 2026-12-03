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
 * holds the image's non-zero 4 KiB blocks, and `<out>.json` says where
 * they go. Everything outside the extents reads as zeros. A fwup image is
 * mostly empty partitions, so the .data file is about the size of the root
 * file system plus the kernel.
 *
 * Without `boot`, the blocks are in disk order (version 1):
 *
 *   { "format": "nerves-unkernel-extents", "version": 1,
 *     "size": <disk size>, "sha256": <of the .data file>,
 *     "extents": [[diskOffset, length], ...] }
 *
 * Extent i starts in the .data file at the sum of the lengths before it.
 *
 * `boot` is a boot read set ([[offset, length], ...], from `check
 * --record`). Its blocks come first in the .data file, then the other
 * blocks, each part in disk order (version 2):
 *
 *   { ..., "version": 2, "boot": <bytes of the boot set in the .data file>,
 *     "extents": [[diskOffset, length, dataOffset], ...] }
 *
 * A page can then stream the first `boot` bytes and fetch the rest only
 * when the guest reads it. Returns { size, dataSize, bootSize }.
 */
export function packImage(image, out, { boot } = {}) {
  const fd = openSync(image, "r");
  const size = fstatSync(fd).size;
  const chunk = Buffer.alloc(16 * 1048576);
  // Non-zero blocks: [diskOffset, bytes, inBootSet].
  const blocks = [];
  const inBoot = bootBlocks(boot);
  try {
    for (let pos = 0; pos < size; pos += chunk.length) {
      const n = readSync(fd, chunk, 0, Math.min(chunk.length, size - pos), pos);
      for (let off = 0; off < n; off += EXTENT_BLOCK) {
        const block = chunk.subarray(off, Math.min(off + EXTENT_BLOCK, n));
        if (block.every((b) => b === 0)) continue;
        const diskOff = pos + off;
        blocks.push([diskOff, Buffer.from(block), inBoot.has(diskOff / EXTENT_BLOCK)]);
      }
    }
  } finally {
    closeSync(fd);
  }

  const ordered = boot ? [...blocks.filter((b) => b[2]), ...blocks.filter((b) => !b[2])] : blocks;
  const hash = createHash("sha256");
  const extents = [];
  let dataSize = 0;
  let bootSize = 0;
  const placed = [];
  for (const [diskOff, data, isBoot] of ordered) {
    hash.update(data);
    placed.push([diskOff, data.length, dataSize]);
    dataSize += data.length;
    if (isBoot) bootSize += data.length;
  }
  // Extents in disk order; neighbors merge when they are adjacent on the
  // disk and in the .data file.
  placed.sort((a, b) => a[0] - b[0]);
  for (const [diskOff, len, dataOff] of placed) {
    const last = extents.at(-1);
    if (last && last[0] + last[1] === diskOff && last[2] + last[1] === dataOff) last[1] += len;
    else extents.push([diskOff, len, dataOff]);
  }

  writeFileSync(`${out}.data`, Buffer.concat(ordered.map((b) => b[1]), dataSize));
  const index = boot
    ? { format: "nerves-unkernel-extents", version: 2, size, sha256: hash.digest("hex"), boot: bootSize, extents }
    : { format: "nerves-unkernel-extents", version: 1, size, sha256: hash.digest("hex"), extents: extents.map(([o, l]) => [o, l]) };
  writeFileSync(`${out}.json`, JSON.stringify(index) + "\n");
  return { size, dataSize, bootSize: boot ? bootSize : 0 };
}

/** The block numbers (EXTENT_BLOCK units) a boot read set covers. */
function bootBlocks(ranges) {
  const set = new Set();
  for (const [off, len] of ranges ?? []) {
    for (let b = Math.floor(off / EXTENT_BLOCK); b * EXTENT_BLOCK < off + len; b++) set.add(b);
  }
  return set;
}

/**
 * A boot read set: wrap `disk.read` to note every block read, and return
 * { ranges() } with the blocks read so far as [[offset, length], ...].
 */
export function recordReads(disk) {
  const seen = new Set();
  const read = disk.read.bind(disk);
  disk.read = (off, views) => {
    const len = views.reduce((sum, v) => sum + v.length, 0);
    for (let b = Math.floor(off / EXTENT_BLOCK); b * EXTENT_BLOCK < off + len; b++) seen.add(b);
    return read(off, views);
  };
  return {
    ranges() {
      const out = [];
      for (const b of [...seen].sort((x, y) => x - y)) {
        const last = out.at(-1);
        if (last && last[0] + last[1] === b * EXTENT_BLOCK) last[1] += EXTENT_BLOCK;
        else out.push([b * EXTENT_BLOCK, EXTENT_BLOCK]);
      }
      return out;
    },
  };
}
