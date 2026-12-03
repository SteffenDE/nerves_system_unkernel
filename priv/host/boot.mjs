#!/usr/bin/env node
// nerves-unkernel: run nerves_system_unkernel firmware in Node or a browser.
//
//   nerves-unkernel image app.fw -o app.img     write a disk image for HTTP hosts
//   nerves-unkernel pack app.fw|app.img -o NAME [--boot READS.json]  write NAME.data and NAME.json, a compact
//                                                image for static hosting (extents.mjs)
//   nerves-unkernel run app.img|app.fw [opts]    boot in this terminal (Ctrl-] quits)
//   nerves-unkernel serve app.img|app.fw [opts]  serve the browser page
//   nerves-unkernel snapshot app.img --expect REGEX -o NAME.snap.gz [opts]
//                                                boot a disk image in place with the boot
//                                                page's devices, snapshot it once the console
//                                                matches REGEX, write the snapshot gzipped;
//                                                the image keeps the disk as of the snapshot
//   nerves-unkernel check app.img|app.fw --expect REGEX [opts]
//                                                boot without a terminal; exit 0 once the
//                                                console matches REGEX, 1 on --fail REGEX,
//                                                timeout or an early exit
//
// run options:   --mem MiB (512)  --snapshot  --net  --append ARGS  --sdk-kernel
// check options: the run options, --fail REGEX, --timeout SECONDS (300), --quiet,
//   --record FILE: write the disk blocks the boot read up to the match plus
//   --settle SECONDS (10) to FILE, for `pack --boot`; the guest gets the boot
//   page's display and GPU, so that it reads what it reads there
// pack options: --boot FILE (a boot read set from check --record: its blocks
//   come first in NAME.data, and the page can fetch the rest lazily)
// snapshot options: --mem MiB (512), --settle SECONDS (4), --timeout SECONDS (300)
// serve options: --host ADDR (127.0.0.1)  --port N (8080)  --log
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createKernel, directBackend, encodeSnapshot, openDisk } from "unkernel/node";
import { fwToImage, packImage, recordReads, writePrefetchHeader } from "./image.mjs";
import { nervesBoot } from "./nerves-loader.mjs";
import { serve } from "./serve.mjs";

const usage = `usage:
  nerves-unkernel image app.fw -o app.img
  nerves-unkernel pack app.fw|app.img -o NAME
  nerves-unkernel run app.img|app.fw [--mem MiB] [--snapshot] [--net] [--append ARGS] [--sdk-kernel]
  nerves-unkernel serve app.img|app.fw [--host ADDR] [--port N] [--log]
  nerves-unkernel check app.img|app.fw --expect REGEX [--fail REGEX] [--timeout S] [--quiet] [--record READS.json [--settle S]] [run options]
  nerves-unkernel snapshot app.img --expect REGEX -o NAME.snap.gz [--mem MiB] [--settle S] [--timeout S]`;

function parse(argv) {
  const opts = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith("--") && a !== "-o") opts._.push(a);
    else if (["--snapshot", "--net", "--log", "--sdk-kernel", "--quiet"].includes(a)) opts[a.slice(2)] = true;
    else opts[a === "-o" ? "out" : a.slice(2)] = argv[++i];
  }
  return opts;
}

// A .fw input becomes a temporary disk image.
function diskImage(input) {
  if (!input.endsWith(".fw")) return input;
  const image = join(mkdtempSync(join(tmpdir(), "nerves-unkernel-")), "firmware.img");
  fwToImage(input, image);
  return image;
}

async function boot(opts, { record = false } = {}) {
  const image = diskImage(opts._[0]);
  const disk = await openDisk(image, { snapshot: !!opts.snapshot });
  // Before the loader: its reads (the kernel) count too.
  const reads = record ? recordReads(disk) : null;
  const boot = await nervesBoot(disk, { extra: opts.append ?? "", log: (m) => process.stderr.write(`[nerves-unkernel] ${m}\n`) });
  const kernel = opts["sdk-kernel"] ? undefined : boot.kernel;
  process.stderr.write(`[nerves-unkernel] slot ${boot.slot}, kernel from ${kernel ? "the image" : "the unkernel SDK"}: ${boot.cmdline}\n`);

  const vm = await createKernel({
    ...(kernel ? { kernel } : {}),
    initrd: null,
    cmdline: boot.cmdline,
    disks: [disk],
    memoryMiB: Number(opts.mem ?? 512),
    ...(opts.net ? { net: directBackend() } : {}),
    ...(record ? { display: PAGE_DISPLAY, gpu: true } : {}),
  });
  if (reads) vm.reads = reads;
  return vm;
}

async function run(opts) {
  const vm = await boot(opts);
  vm.onOutput((bytes) => process.stdout.write(bytes));

  const stdin = process.stdin;
  if (stdin.isTTY) {
    stdin.setRawMode(true);
    vm.resize(process.stdout.columns, process.stdout.rows);
    process.stdout.on("resize", () => vm.resize(process.stdout.columns, process.stdout.rows));
  }
  stdin.on("data", (b) => {
    if (stdin.isTTY && b.includes(0x1d)) return vm.stop(); // Ctrl-]
    vm.write(b);
  });

  const { code, kind } = await vm.exited;
  if (stdin.isTTY) stdin.setRawMode(false);
  process.stderr.write(`\n[nerves-unkernel] exited: ${kind} (${code})\n`);
  process.exit(kind === "halt" ? code : 1);
}

// Boot and watch the console. Resolves with the exit code for the process.
async function check(opts) {
  if (!opts.expect) throw new Error("check: --expect REGEX is required");
  const expect = new RegExp(opts.expect);
  const fail = opts.fail ? new RegExp(opts.fail) : null;
  const timeoutMs = Number(opts.timeout ?? 300) * 1000;
  const started = Date.now();
  const vm = await boot(opts, { record: !!opts.record });
  const decoder = new TextDecoder();
  let text = "";

  const outcome = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ ok: false, why: `timeout after ${timeoutMs / 1000} s` }), timeoutMs);
    vm.onOutput((bytes) => {
      if (!opts.quiet) process.stdout.write(bytes);
      text = (text + decoder.decode(bytes, { stream: true })).slice(-65536);
      const failed = fail && text.match(fail);
      const matched = text.match(expect);
      if (failed) { clearTimeout(timer); resolve({ ok: false, why: `console matched --fail: ${failed[0]}` }); }
      else if (matched) { clearTimeout(timer); resolve({ ok: true, why: `console matched: ${matched[0]}` }); }
    });
    vm.exited.then(({ kind, code }) => {
      clearTimeout(timer);
      resolve({ ok: false, why: `kernel exited (${kind} ${code}) before a match` });
    });
  });

  const seconds = ((Date.now() - started) / 1000).toFixed(1);
  if (outcome.ok && vm.reads) {
    // Let the app start up past the match (a UI drawing its first frames).
    await new Promise((r) => setTimeout(r, Number(opts.settle ?? 10) * 1000));
    const ranges = vm.reads.ranges();
    const bytes = ranges.reduce((sum, [, len]) => sum + len, 0);
    writeFileSync(opts.record, JSON.stringify({ format: "nerves-unkernel-reads", version: 1, ranges }) + "\n");
    process.stderr.write(`\n[nerves-unkernel] boot read ${(bytes / 1048576).toFixed(1)} MiB of the disk: ${opts.record}\n`);
  }
  if (!outcome.ok && opts.quiet) {
    // --quiet hid the console; show its end so the failure can be diagnosed.
    process.stderr.write(`\n[nerves-unkernel] last console output:\n${text.slice(-2048)}\n`);
  }
  process.stderr.write(`\n[nerves-unkernel] check ${outcome.ok ? "passed" : "failed"} after ${seconds} s: ${outcome.why}\n`);
  // Give the guest a moment to power off on its own (it may be shutting
  // down after printing), then stop it so disk writes are flushed or dropped.
  await Promise.race([vm.exited, new Promise((r) => setTimeout(r, 15000))]);
  await vm.stop?.();
  return outcome.ok ? 0 : 1;
}

// The devices of the boot page (web/index.html): a restore needs the same.
export const PAGE_DISPLAY = { width: 640, height: 480 };

// Boot a disk image in place (its file keeps the guest's writes), snapshot it
// at the console's REGEX, and write the snapshot gzipped. The page restores
// it against the packed image of the same file.
async function snapshot(opts) {
  if (!opts.expect || !opts.out) throw new Error("snapshot: --expect REGEX and -o NAME.snap.gz are required");
  const image = opts._[0];
  if (image.endsWith(".fw")) throw new Error("snapshot: give a disk image (mix nerves.unkernel.image), not a .fw");
  const expect = new RegExp(opts.expect);
  const timeoutMs = Number(opts.timeout ?? 300) * 1000;
  const disk = await openDisk(image);
  const boot = await nervesBoot(disk);
  const started = Date.now();
  const vm = await createKernel({
    ...(boot.kernel ? { kernel: boot.kernel } : {}),
    initrd: null,
    cmdline: boot.cmdline,
    disks: [disk],
    memoryMiB: Number(opts.mem ?? 512),
    display: PAGE_DISPLAY,
  });
  let text = "";
  const decoder = new TextDecoder();
  vm.onOutput((bytes) => { text = (text + decoder.decode(bytes, { stream: true })).slice(-65536); });
  while (!expect.test(text)) {
    if (Date.now() - started > timeoutMs) {
      process.stderr.write(`[nerves-unkernel] snapshot: no match within ${timeoutMs / 1000} s; last console output:\n${text.slice(-2048)}\n`);
      await vm.stop();
      return 1;
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  // Let the boot settle (late log lines, the board connecting) before saving.
  await new Promise((r) => setTimeout(r, Number(opts.settle ?? 4) * 1000));
  try {
    const snap = await vm.snapshot({ stop: true });
    const gz = gzipSync(encodeSnapshot(snap), { level: 9 });
    writeFileSync(opts.out, gz);
    process.stderr.write(`[nerves-unkernel] snapshot after ${((Date.now() - started) / 1000).toFixed(1)} s: ${opts.out}, ${(gz.length / 1048576).toFixed(1)} MiB\n`);
    return 0;
  } catch (err) {
    process.stderr.write(`[nerves-unkernel] snapshot failed: ${err.message}\n`);
    await vm.stop?.();
    return 1;
  }
}

const [cmd, ...rest] = process.argv.slice(2);
const opts = parse(rest);
if (!opts._[0]) {
  console.error(usage);
  process.exit(255);
}
if (cmd === "image") {
  if (!opts.out) throw new Error("image: -o app.img is required");
  fwToImage(opts._[0], opts.out);
  const prefetch = writePrefetchHeader(opts.out);
  console.log(`${opts.out}: ${prefetch ? `prefetch ${(prefetch / 1048576).toFixed(1)} MiB` : "no erofs in partition 1, no prefetch header"}`);
} else if (cmd === "pack") {
  if (!opts.out) throw new Error("pack: -o NAME is required");
  const boot = opts.boot ? JSON.parse(readFileSync(opts.boot, "utf8")) : null;
  if (boot && boot.format !== "nerves-unkernel-reads") throw new Error(`pack: ${opts.boot} is not a boot read set (check --record)`);
  const { size, dataSize, bootSize } = packImage(diskImage(opts._[0]), opts.out, { boot: boot?.ranges });
  const bootNote = boot ? `, boot set first: ${(bootSize / 1048576).toFixed(1)} MiB` : "";
  console.log(`${opts.out}.data: ${(dataSize / 1048576).toFixed(1)} MiB of a ${(size / 1048576).toFixed(1)} MiB disk${bootNote}`);
} else if (cmd === "run") {
  await run(opts);
} else if (cmd === "snapshot") {
  process.exit(await snapshot(opts));
} else if (cmd === "check") {
  process.exit(await check(opts));
} else if (cmd === "serve") {
  const image = diskImage(opts._[0]);
  if (image !== opts._[0]) writePrefetchHeader(image);
  await serve({ image, host: opts.host, port: Number(opts.port ?? 8080), log: !!opts.log });
  console.log(`http://${opts.host ?? "127.0.0.1"}:${opts.port ?? 8080}/`);
} else {
  console.error(usage);
  process.exit(255);
}
