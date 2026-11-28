// Checks the loader's slot selection and boot counting on a disk image.
//   node test-loader.mjs firmware.img   (the image is opened as a snapshot)
import assert from "node:assert/strict";
import { openDisk } from "unkernel/node";
import { nervesBoot, readNervesEnv, writeNervesEnv } from "./nerves-loader.mjs";

const disk = await openDisk(process.argv[2], { snapshot: true });

// A fresh image boots slot A with its own kernel.
let boot = await nervesBoot(disk);
assert.equal(boot.slot, "a");
assert.ok(boot.kernel && new TextDecoder().decode(boot.kernel.subarray(1, 4)) === "asm");

// Pretend an upgrade to slot B happened and B never validates.
const env = await readNervesEnv(disk);
Object.assign(env, {
  nerves_fw_active: "b", upgrade_available: "1", bootcount: "0",
  "b.kernel_args": "root=/dev/wda2 rootfstype=erofs ro", "b.nerves_fw_platform": "unkernel",
  "b.kernel_lba": env["a.kernel_lba"],
});
await writeNervesEnv(disk, env);
const slots = [];
for (let i = 0; i < 4; i++) slots.push((await nervesBoot(disk)).slot);
assert.deepEqual(slots, ["b", "b", "b", "a"]);
const after = await readNervesEnv(disk);
assert.equal(after.nerves_fw_active, "a");
assert.equal(after.upgrade_available, "0");

// A validated upgrade (upgrade_available=0) keeps its slot.
Object.assign(after, { nerves_fw_active: "b", upgrade_available: "0" });
await writeNervesEnv(disk, after);
assert.equal((await nervesBoot(disk)).slot, "b");
console.log("loader: ok");
