// Compare the two ways the boot page can download a packed example: "full"
// (stream all of NAME.data) and "lazy" (stream the boot read set, fetch the
// rest when the guest reads it). Boots the example in Node from a local HTTP
// server with a simulated network, once per mode, through the page's own
// disk code (priv/host/extents.mjs) and unkernel's HttpBase.
//
//   node example-gallery/measure-fetch.mjs FIRMWARE_DIR NAME --expect REGEX
//        [--settle S] [--latency MS] [--rate MBIT] [--timeout S] [--json FILE]
//
// FIRMWARE_DIR holds NAME.json and NAME.data (pack --boot). The guest gets
// the boot page's display and GPU, like check --record. Times depend on the
// runner's CPU; the byte counts are what to compare. Prints a summary and,
// with --json, writes the numbers to FILE.
import { createServer } from "node:http";
import { openSync, closeSync, fstatSync, readFileSync, readSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { gzipSync } from "node:zlib";
import * as sdk from "unkernel/node";
import { openDeviceDisk } from "../priv/host/extents.mjs";
import { nervesBoot } from "../priv/host/nerves-loader.mjs";

const args = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : dflt;
};
const [dir, name] = args.filter((a, i) => !a.startsWith("--") && !args[i - 1]?.startsWith("--"));
if (!dir || !name || !opt("expect")) {
  console.error("usage: measure-fetch.mjs FIRMWARE_DIR NAME --expect REGEX [--settle S] [--latency MS] [--rate MBIT] [--timeout S] [--json FILE]");
  process.exit(2);
}
const expect = new RegExp(opt("expect"));
const settle = Number(opt("settle", 10)) * 1000;
const latency = Number(opt("latency", 40));
const rate = (Number(opt("rate", 50)) * 1e6) / 8; // bytes per second
const timeout = Number(opt("timeout", 300)) * 1000;

// --- A static server for FIRMWARE_DIR: Range requests, a strong ETag, a
// delay before each response and one bandwidth limit shared by all of them.
let budget = 0;
let last = Date.now();
async function take(n) {
  for (;;) {
    const now = Date.now();
    budget = Math.min(rate / 4, budget + ((now - last) / 1000) * rate);
    last = now;
    if (budget >= n) {
      budget -= n;
      return;
    }
    await new Promise((r) => setTimeout(r, Math.max(1, ((n - budget) / rate) * 1000)));
  }
}

const server = createServer(async (req, res) => {
  const file = join(dir, decodeURIComponent(new URL(req.url, "http://x").pathname).replace(/^\/+/, ""));
  let fd;
  try {
    fd = openSync(file, "r");
  } catch {
    res.writeHead(404).end();
    return;
  }
  try {
    const { size, mtimeMs } = fstatSync(fd);
    let start = 0, end = size - 1, status = 200;
    const range = /^bytes=(\d+)-(\d*)$/.exec(req.headers.range ?? "");
    if (range) {
      start = Number(range[1]);
      end = range[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
      status = 206;
    }
    await new Promise((r) => setTimeout(r, latency));
    res.writeHead(status, {
      "content-length": end - start + 1,
      "accept-ranges": "bytes",
      etag: `"${size}-${Math.round(mtimeMs)}"`,
      ...(status === 206 ? { "content-range": `bytes ${start}-${end}/${size}` } : {}),
    });
    const buf = Buffer.alloc(64 * 1024);
    for (let pos = start; pos <= end && !res.destroyed; ) {
      const n = readSync(fd, buf, 0, Math.min(buf.length, end - pos + 1), pos);
      await take(n);
      if (!res.write(buf.subarray(0, n))) await new Promise((r) => res.once("drain", r));
      pos += n;
    }
    res.end();
  } finally {
    closeSync(fd);
  }
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const base = `http://127.0.0.1:${server.address().port}`;

// --- One boot per mode.
async function measure(mode) {
  const started = Date.now();
  const { disk, http, fetched } = await openDeviceDisk(sdk, { extents: `${base}/${name}`, name, persist: false, fetch: mode, log: () => {} });
  const boot = await nervesBoot(disk, {});
  const vm = await sdk.createKernel({
    ...(boot.kernel ? { kernel: boot.kernel } : {}),
    initrd: null,
    cmdline: boot.cmdline,
    disks: [disk],
    memoryMiB: 512,
    display: { width: 640, height: 480 },
    gpu: true,
  });
  const decoder = new TextDecoder();
  let text = "";
  vm.onOutput((b) => {
    text = (text + (typeof b === "string" ? b : decoder.decode(b, { stream: true }))).slice(-65536);
  });
  while (!expect.test(text)) {
    if (Date.now() - started > timeout) {
      await vm.stop?.();
      throw new Error(`${name} (${mode}): no match for ${expect} within ${timeout / 1000} s; last output:\n${text.slice(-1500)}`);
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  const ready = { seconds: (Date.now() - started) / 1000, bytes: http.stats.bytes, requests: http.stats.requests };
  await new Promise((r) => setTimeout(r, settle));
  const after = { bytes: http.stats.bytes, requests: http.stats.requests };
  await vm.stop?.();
  return { mode: fetched, ready, after };
}

const index = JSON.parse(readFileSync(join(dir, `${name}.json`), "utf8"));
const data = readFileSync(join(dir, `${name}.data`));
const result = {
  name,
  data_bytes: data.length,
  // What a full download costs from a host that gzips it (GitHub Pages does;
  // Range responses are not compressed: browsers send them as identity).
  data_gzip_bytes: gzipSync(data, { level: 6 }).length,
  boot_bytes: index.boot ?? 0,
  network: { latency_ms: latency, mbit: (rate * 8) / 1e6 },
  settle_s: settle / 1000,
  full: await measure("full"),
  lazy: index.version === 2 ? await measure("lazy") : null,
};
server.close();

const mib = (n) => `${(n / 1048576).toFixed(1)} MiB`;
console.log(`${name}: full ${mib(result.data_bytes)} (gzip ${mib(result.data_gzip_bytes)}), shell after ${result.full.ready.seconds.toFixed(1)} s`);
if (result.lazy) {
  const l = result.lazy;
  console.log(`${name}: lazy ${mib(l.ready.bytes)} at the shell (${l.ready.requests} requests), ${mib(l.after.bytes)} after ${settle / 1000} s more (${l.after.requests} requests), shell after ${l.ready.seconds.toFixed(1)} s`);
}
if (opt("json")) writeFileSync(opt("json"), JSON.stringify(result, null, 2) + "\n");
process.exit(0);
