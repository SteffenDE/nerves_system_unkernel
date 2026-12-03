// Open a compact "extent" disk image (image.mjs packImage) in a browser.
//
// NAME.json lists where the non-zero data of the disk lies; NAME.data holds
// that data (image.mjs packImage). The data file is read with unkernel's
// HttpBase, and the guest's writes go to a copy-on-write overlay in
// IndexedDB.
//
// Two ways to fetch the data file of a version 2 image (pack --boot), which
// keeps the boot read set at its start:
//   "full" (default): stream the boot read set, then fetch the rest in the
//          background once the boot is quiet (Range requests of 4 MiB).
//   "lazy": stream the boot read set, and fetch everything else with Range
//          requests only when the guest reads it.
// A version 1 image is streamed whole in one request.
//
// Only Range requests are used for version 2 images. A plain GET of the
// whole file after the first Range request (HttpBase's prefetch of the
// whole image) can come back from Chrome's cache as a 200 that ends after
// the cached range; HttpBase then reads everything lazily in small pieces.

/** A DiskBase that maps disk offsets onto the extents of a data file. */
export class ExtentBase {
  constructor(index, data) {
    if (index.format !== "nerves-unkernel-extents" || ![1, 2].includes(index.version)) {
      throw new Error("not a nerves-unkernel extent index (version 1 or 2)");
    }
    this.size = index.size;
    this.identity = `nerves-unkernel-extents:${index.sha256}`;
    this.data = data;
    // [diskStart, diskEnd, dataStart], sorted by diskStart. Version 1 data
    // is in disk order; version 2 gives each extent's data offset.
    this.map = [];
    let dataPos = 0;
    for (const [off, len, dataOff] of index.extents) {
      this.map.push([off, off + len, index.version === 2 ? dataOff : dataPos]);
      dataPos += len;
    }
  }

  // Index of the first extent that ends after `off`.
  #first(off) {
    let lo = 0, hi = this.map.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (this.map[mid][1] <= off) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  }

  async read(off, len) {
    const out = new Uint8Array(len);
    const end = off + len;
    const pending = [];
    for (let i = this.#first(off); i < this.map.length && this.map[i][0] < end; i++) {
      const [start, stop, dataStart] = this.map[i];
      const from = Math.max(start, off);
      const to = Math.min(stop, end);
      pending.push(
        Promise.resolve(this.data.read(dataStart + (from - start), to - from)).then((bytes) => out.set(bytes, from - off)),
      );
    }
    await Promise.all(pending);
    return out;
  }
}

/**
 * Open NAME.json and NAME.data (URLs relative to the page) as a writable
 * disk. `name` keys the IndexedDB overlay; an overlay saved for other image
 * data is dropped.
 */
export async function openExtentDisk(sdk, url, { name = url, persist = true, fetch: mode = "full", log } = {}) {
  const { disk } = await openDeviceDisk(sdk, { extents: url, name, persist, fetch: mode, log });
  return disk;
}

/**
 * The device's disk, for both image kinds: `extents` (NAME, for NAME.json and
 * NAME.data) or `image` (a raw disk image read with Range requests). Writes
 * go to a copy-on-write overlay in IndexedDB under `name`.
 *
 * `fetch`: "full" or "lazy", for extent images (see the top of this file).
 * An image without a boot read set (version 1) is always fetched whole.
 *
 * `seed`: replace the overlay with these blocks first ([block, data] pairs,
 * from a saved snapshot), so the disk is exactly as it was then.
 *
 * Returns { disk, store, identity, http, fetched }: the CowDisk, its IdbStore
 * (null without IndexedDB), the base image's identity (compatibility of
 * saved snapshots), the HttpBase (its `stats` count requests and bytes) and
 * how the data is fetched ("full" or "lazy").
 */
export async function openDeviceDisk(sdk, { extents, image, name, persist = true, fetch: mode = "full", seed, log }) {
  const { HttpBase, CowDisk, IdbStore } = sdk;
  // Relative to the page; absolute URLs also work without one (Node).
  const url = (path) => new URL(path, globalThis.location?.href).href;
  let base, http, fetched = "full";
  if (extents) {
    const index = await (await fetch(url(`${extents}.json`), { cache: "no-cache" })).json();
    const dataSize = index.extents.reduce((sum, [, len]) => sum + len, 0);
    const boot = index.version === 2 && index.boot > 0 ? index.boot : 0;
    if (boot && mode === "lazy") fetched = "lazy";
    http = await HttpBase.open(url(`${extents}.data`), {
      prefetch: boot || dataSize,
      background: boot && mode !== "lazy" ? dataSize : false,
      strict: true,
      log,
    });
    base = new ExtentBase(index, http);
  } else {
    http = base = await HttpBase.open(url(image), { log });
  }
  const store = persist && typeof indexedDB !== "undefined" ? new IdbStore(name, { log }) : null;
  if (store && seed) await store.seed(seed, base.identity);
  const disk = await new CowDisk(base, { store, log }).open({ onMismatch: "clear" });
  return { disk, store, identity: base.identity, http, fetched };
}
