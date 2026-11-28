// Saved snapshots of the device, kept in this browser (IndexedDB database
// "nerves-unkernel-snapshots").
//
// A snapshot only resumes on the disk exactly as it was when it was taken,
// so each record holds the machine (encodeSnapshot, gzipped) and a copy of
// the disk overlay (the blocks the device had written, IdbStore.readAll()).
// Restoring seeds the overlay with that copy and then restores the machine.
//
// Record: { id, disk, label, createdAt, base, kernel, memoryMiB, size,
//           snapshot: Blob (gzip), overlay: Blob, blocks: number[] }
//   disk     the overlay's store name (one device per image on this page)
//   base     identity of the image under the overlay; another one: incompatible
//   kernel   the kernel build (KernelSnapshot.fingerprint)

const DB = "nerves-unkernel-snapshots";
const STORE = "snapshots";
const BLOCK = 4096;

function db() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB, 1);
    req.onupgradeneeded = () => {
      const s = req.result.createObjectStore(STORE, { keyPath: "id" });
      s.createIndex("disk", "disk");
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

function tx(mode, fn) {
  return db().then((d) => new Promise((resolve, reject) => {
    const t = d.transaction(STORE, mode);
    const result = fn(t.objectStore(STORE));
    t.oncomplete = () => { d.close(); resolve(result.result ?? result); };
    t.onerror = () => { d.close(); reject(t.error); };
  }));
}

async function gzip(bytes) {
  return new Response(new Blob([bytes]).stream().pipeThrough(new CompressionStream("gzip"))).blob();
}

export async function gunzip(blobOrResponse) {
  const body = blobOrResponse instanceof Blob ? blobOrResponse.stream() : blobOrResponse.body;
  return new Uint8Array(await new Response(body.pipeThrough(new DecompressionStream("gzip"))).arrayBuffer());
}

/** Saved snapshots of the device `disk`, newest first, without their data. */
export async function listSnapshots(disk) {
  const all = await tx("readonly", (s) => s.index("disk").getAll(disk));
  return all
    .map(({ snapshot, overlay, blocks, ...meta }) => meta)
    .sort((a, b) => b.createdAt - a.createdAt);
}

/** Save a snapshot (KernelSnapshot) with the overlay blocks it goes with. */
export async function saveSnapshot({ sdk, disk, label, base, memoryMiB, snapshot, overlay }) {
  const encoded = await gzip(sdk.encodeSnapshot(snapshot));
  const blocks = [...overlay.keys()].sort((a, b) => a - b);
  const data = new Uint8Array(blocks.length * BLOCK);
  blocks.forEach((b, i) => data.set(overlay.get(b).subarray(0, BLOCK), i * BLOCK));
  const overlayBlob = await gzip(data);
  const record = {
    id: crypto.randomUUID(),
    disk,
    label,
    createdAt: Date.now(),
    base,
    kernel: snapshot.fingerprint,
    memoryMiB,
    size: encoded.size + overlayBlob.size,
    snapshot: encoded,
    overlay: overlayBlob,
    blocks,
  };
  await tx("readwrite", (s) => s.put(record));
  return record.id;
}

/** A saved snapshot: { meta, snapshot: KernelSnapshot, overlay: [block, data][] }. */
export async function loadSnapshot(sdk, id) {
  const record = await tx("readonly", (s) => s.get(id));
  if (!record) throw new Error("This snapshot no longer exists.");
  const snapshot = sdk.decodeSnapshot(await gunzip(record.snapshot));
  const data = await gunzip(record.overlay);
  const overlay = record.blocks.map((b, i) => [b, data.slice(i * BLOCK, (i + 1) * BLOCK)]);
  const { snapshot: _s, overlay: _o, blocks: _b, ...meta } = record;
  return { meta, snapshot, overlay };
}

export async function deleteSnapshot(id) {
  await tx("readwrite", (s) => s.delete(id));
}

/** Why a saved snapshot cannot resume on this page, or null if it can. */
export function incompatibility(meta, { base, memoryMiB, kernel }) {
  if (meta.base !== base) return "Saved with other firmware.";
  if (meta.memoryMiB !== memoryMiB) return `Saved with ${meta.memoryMiB} MiB of memory.`;
  if (kernel && meta.kernel !== kernel) return "Saved with another kernel build.";
  return null;
}
