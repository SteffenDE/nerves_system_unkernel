# nerves_system_unkernel

A Nerves system whose "hardware" is a browser tab or a Node process. Firmware
built with it boots on [unkernel](https://github.com/pithings/unkernel): Linux
compiled to WebAssembly, with an aarch64 CPU emulator (kwemu) that runs the
Nerves user space unmodified.

**Status: prototype.** The pieces below have been checked one by one (see
[Verification](#verification)). The Buildroot build of this system has not
been run yet.

## How it works

| Layer | On hardware (for example qemu_aarch64) | Here |
| --- | --- | --- |
| Kernel | Linux built by Buildroot | unkernel's prebuilt `unkernel.wasm`, downloaded by `package/unkernel` |
| Boot loader | little_loader or U-Boot | `host/nerves-loader.mjs`, run by the host |
| Disk | virtio or eMMC (`/dev/vda`, `/dev/mmcblk0`) | an image file or HTTP URL attached as `/dev/wda` |
| Console | `ttyAMA0` | `hvc0` |
| Root file system | squashfs | erofs with zstd |
| App data | f2fs on `/dev/vda3` | ext4 on `/dev/wda3` |

User space is a normal aarch64 Nerves root file system built with the Nerves
aarch64 toolchain. OTP's BEAM runs with its aarch64 JIT.

### Kernel

Buildroot does not build a kernel (`BR2_LINUX_KERNEL` is off).
`package/unkernel` downloads the pinned `unkernel-up.wasm` from unkernel's
GitHub release and checks its SHA-256. `scripts/mkunkernelimg.py` then drops
the bundle sections that a Nerves boot does not use: the base initramfs, the
data disk template and the default command line. It writes two files:

- `images/unkernel.wasm`: the stripped module, 8.3 MB from the release's 9.9 MB.
- `images/unkernel.img`: the same module gzipped (2.7 MB) behind a 32-byte
  `NERVESKW` header. fwup writes it to the kernel slot of the active firmware
  slot, so a firmware update also updates the kernel.

`BR2_PACKAGE_UNKERNEL_CUSTOM_WASM` takes a path to a locally built
`unkernel.wasm` instead of the release download.

Building unkernel from source inside Buildroot is not planned for now:

- It needs Zig 0.16, clang 22 and a patched LLVM 22 `wasm-ld`. Buildroot's
  `linux` package assumes the target architecture and toolchain, which do not
  apply here.
- unkernel's first build takes about 12 minutes and 5 GiB, most of it for
  `wasm-ld`.
- The kernel does not depend on the user space. The same `unkernel.wasm` boots
  any aarch64 root file system, so a prebuilt kernel loses nothing.

Kernel configuration changes, such as a watchdog driver, should go to
unkernel's `kw_defconfig` upstream. A custom build can be used through
`BR2_PACKAGE_UNKERNEL_CUSTOM_WASM` until then.

### Root file system

unkernel's kernel has erofs with zstd but no squashfs or f2fs. Its lz4
decompression fails on reads, so Nerves' default erofs flags (lz4hc) do not
work. `mix.exs` sets this default for apps through the Nerves 2.0 `nerves:`
key:

```elixir
rootfs_type: {:erofs, ["-b", "4096", "-C", "131072", "-zzstd,level=15", "-T", "0", "-U", "00000000-0000-0000-0000-000000000000"]}
```

`-Efragments` is left out: with erofs-utils 1.8.6 it produced files that read
back corrupted. An app can override the setting with
`config :nerves, :firmware, rootfs_type: ...`.

`mix firmware` runs `mkfs.erofs` on the build host, which needs erofs-utils
with zstd support (Debian trixie's package has it; Alpine 3.22's does not).

### Disk layout

```
+----------------------------+
| MBR                        |  bytes 0-445 may hold an unkernel prefetch header
| Nerves KV (U-Boot env)     |  block 16, 128 KiB
| p0: Rootfs A (erofs)       |  /dev/wda1, 100 MiB
| p1: Rootfs B (erofs)       |  /dev/wda2, 100 MiB
| Kernel A (unkernel.img)    |  16 MiB, read by the host loader
| Kernel B (unkernel.img)    |  16 MiB
| p2: Application (ext4)     |  /dev/wda3, mounted at /root
+----------------------------+
```

Rootfs A comes right after the KV store. An HTTP host can then fetch
everything a boot from slot A reads (MBR, KV store, rootfs A) as one prefix
of the file. The kernel slots sit after the root file systems for the same
reason.

### Boot

The host loader (`host/nerves-loader.mjs`) runs before the kernel:

1. Read the Nerves KV store and pick `nerves_fw_active`.
2. If `upgrade_available=1`, count the boot. After 3 boots without
   `Nerves.Runtime.validate_firmware()`, switch back to the other slot.
3. Load the kernel from `<slot>.kernel_lba`. An image without one falls back
   to the kernel in the unkernel npm package.
4. Boot with `console=hvc0` plus `<slot>.kernel_args`, no initramfs.

## Using it

Add the system to an app like any other Nerves system:

```elixir
{:nerves_system_unkernel, path: "../nerves_system_unkernel", runtime: false, targets: :unkernel, nerves: [compile: true]}
```

```sh
MIX_TARGET=unkernel mix firmware
```

The host tools in `host/` need Node 24 and fwup:

```sh
cd host && npm install
node boot.mjs run app.fw                       # boot in this terminal; Ctrl-] quits
node boot.mjs image app.fw -o app.img          # disk image with a prefetch header
node boot.mjs serve app.img --host 0.0.0.0     # browser page at http://HOST:8080/
```

The browser page needs JSPI: Chrome or Edge 137+, Firefox 153+, or Safari 27+.
It reads the image lazily over HTTP. The prefetch header written by `image`
makes it fetch the boot set in one streamed request. Changes the device makes
to its disk are kept in IndexedDB.

For faster boots, start the release with `-mode interactive` instead of
`-mode embedded` in the app's `rel/vm.args.eex`. Embedded mode loads every
module at startup, and the BEAM JIT compiles each one under emulation.

## Verification

Results from 2026-11-28. The Buildroot build itself has not run yet; these
checks used a stand-in system artifact: the prebuilt qemu_aarch64 system
artifact with this repository's fwup files, kernel image and
`rootfs_overlay/etc` files.

| Check | Result |
| --- | --- |
| `mix firmware` with this system (Nerves 2.0.0-pre.10) | builds an erofs root file system with the zstd flags above |
| `boot.mjs image` and `boot.mjs run` | boots slot A with the kernel from the image, IEx on `hvc0`, `nerves_fw_platform` = `unkernel` |
| `host/test-loader.mjs` | slot selection and fallback after 3 unvalidated boots |
| Time to IEx, `-mode interactive`, earlier prototype image | 3.6 s on an iPhone (Safari, over Tailscale HTTPS), 7.5-8.8 s in headless Chrome and about 10 s in Node on the build host |

Known gaps in the stand-in check: its root file system has no `mkfs.ext4`, so
`/root` was not formatted or mounted. This system adds e2fsprogs for that.

## Not done yet

- Run the Buildroot build and a CI workflow that publishes system artifacts.
  `@github_organization` in `mix.exs` is a placeholder.
- Firmware updates from inside the guest (`fwup -t upgrade` on `/dev/wda`),
  tested end to end.
- A watchdog for nerves_heart. unkernel's kernel has no watchdog driver;
  nerves_heart runs without one and logs that.
- Networking. unkernel's SDK has user-mode NAT on Node (`run --net`) and Wisp
  in browsers. Neither is wired into the browser page yet.
- The SMP kernel (`unkernel-smp.wasm`). Two CPUs did not shorten boot to IEx
  in a Node test.
