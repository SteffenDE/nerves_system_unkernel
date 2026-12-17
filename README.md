# nerves_system_unkernel

A Nerves system whose "hardware" is a browser tab or a Node process. Firmware
built with it boots on [unkernel](https://github.com/pithings/unkernel): Linux
compiled to WebAssembly, with an aarch64 CPU emulator (kwemu) that runs the
Nerves user space unmodified.

**Status: prototype (v0.2.0).** The system builds and boots in Node and in
browsers; see [Verification](#verification) and the
[example gallery](https://steffende.github.io/nerves_system_unkernel/).

## How it works

| Layer | On hardware (for example qemu_aarch64) | Here |
| --- | --- | --- |
| Kernel | Linux built by Buildroot | unkernel built from the `unkernel` submodule with our patches, by CI; `package/unkernel` downloads the pinned build |
| Boot loader | little_loader or U-Boot | `priv/host/nerves-loader.mjs`, run by the host |
| Disk | virtio or eMMC (`/dev/vda`, `/dev/mmcblk0`) | an image file or HTTP URL attached as `/dev/wda` |
| Console | `ttyAMA0` | `hvc0` |
| Root file system | squashfs | erofs with zstd |
| App data | f2fs on `/dev/vda3` | ext4 on `/dev/wda3` |

User space is a normal aarch64 Nerves root file system built with the Nerves
aarch64 toolchain. OTP's BEAM runs with its aarch64 JIT.

### Kernel

The kernel is built from the `unkernel` submodule
([pithings/unkernel](https://github.com/pithings/unkernel)) with the patches
in `unkernel-patches/`, outside Buildroot. Buildroot's `linux` package
assumes the target architecture and toolchain, but this kernel is
WebAssembly, built with clang 22, Zig 0.16 and a patched LLVM 22 `wasm-ld`.

| Path | What |
| --- | --- |
| `unkernel/` | git submodule, bumped weekly by Dependabot |
| `unkernel-patches/*.patch` | patches to unkernel, applied with `git am` |
| `unkernel-patches/nerves.config` | extra kernel options (softdog, LED class and `uleds`, gpiolib with `gpio-sim`) |
| `unkernel-patches/host-assets` | the unkernel npm release whose GL and Vulkan host assets go into our SDK build |
| `scripts/unkernel.sh` | builds the kernel bundle and the SDK, computes the build key, pins it |
| `unkernel.lock` | the pinned build: key and SHA-256 of the kernel bundle |

The build key is the submodule commit plus a hash of `unkernel-patches/`
and the build script. CI (`unkernel` job) builds each key once, in
`scripts/unkernel.Dockerfile`, and publishes the GitHub release
`unkernel-<key>` with two assets:

- `unkernel-<key>.wasm`: the kernel bundle, including the base initramfs
  that holds `kwbox`.
- `unkernel-sdk-<key>.tgz`: the JavaScript SDK built from the same commit.
  The kernel imports host functions from the SDK, so the two must match.
  `priv/host` and `example-gallery` depend on this tarball.

`package/unkernel` downloads the bundle that `unkernel.lock` pins and checks
its SHA-256, so building the system needs no WebAssembly toolchain. Without
a pinned key it uses the upstream release the submodule started from.
`scripts/mkunkernelimg.py` then extracts `kwbox` and drops the bundle
sections a Nerves boot does not use (base initramfs, data disk template,
default command line). It writes:

- `images/unkernel.wasm`: the stripped module.
- `images/unkernel.img`: the same module gzipped behind a 32-byte `NERVESKW`
  header. fwup writes it to the kernel slot of the active firmware slot, so a
  firmware update also updates the kernel.

`BR2_PACKAGE_UNKERNEL_CUSTOM_WASM` takes a path to a locally built bundle
instead.

#### Updating unkernel

1. Change the submodule (`git -C unkernel checkout COMMIT`) or
   `unkernel-patches/`. Dependabot opens a weekly PR for the submodule.
2. Make the patches apply: `scripts/unkernel.sh docker-build out` builds
   locally (it needs Docker); fix or refresh the patches with
   `git format-patch` from a tree with them applied.
3. Push to a branch of this repository. CI builds and publishes
   `unkernel-<key>`. Dependabot's own runs only test the build.
4. Run `scripts/unkernel.sh lock` and commit `unkernel.lock`,
   `priv/host/package*.json` and `example-gallery/package*.json`. CI's
   `unkernel-lock` job fails until this is done.
5. If the bump crosses an unkernel release that changed the GL renderer or
   the Vulkan translator, update `unkernel-patches/host-assets`.

### Root file system

unkernel's kernel has erofs (zstd, lz4, lzma) and squashfs, but no f2fs.
Before unkernel 0.3.0 its lz4 decompression failed on reads, so the system
uses erofs with zstd, as unkernel's own distro images do. `mix.exs` sets this
default for apps through the Nerves 2.0 `nerves:` key:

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

The host loader (`priv/host/nerves-loader.mjs`) runs before the kernel:

1. Read the Nerves KV store and pick `nerves_fw_active`.
2. If `upgrade_available=1`, count the boot. After 3 boots without
   `Nerves.Runtime.validate_firmware()`, switch back to the other slot.
3. Load the kernel from `<slot>.kernel_lba`. An image without one falls back
   to the kernel in the unkernel npm package.
4. Boot with `console=hvc0` plus `<slot>.kernel_args`, no initramfs.

### Guest agent

`package/unkernel` also installs unkernel's guest tool `/usr/bin/kwbox`. It is
extracted from the same release bundle as the kernel, so the two always
match. erlinit starts `kwbox tty serve` next to Erlang through
`/usr/lib/unkernel/with-agent`, which wraps nbtty (`--alternate-exec`).
erlinit's `--pre-run-exec` does not work for this: the agent did not keep
running when started from it.

The agent lets the host use the SDK's guest API, all over vsock:

- `vm.exec()` and `vm.spawn()`: run programs and shells in the device.
- `vm.connect()` and `vm.fetch()`: reach TCP servers on the device's
  loopback, such as a Phoenix app.
- Byte streams on other vsock ports, which `unkernel-hw` uses (below).

### Screen and virtual hardware

The browser page (`priv/host/web/index.html`) gives the device a display in
two forms:

- a 640x480 framebuffer, `/dev/fb0`;
- a virtio-gpu device, `/dev/dri/card0` and `/dev/dri/renderD128`, with KMS.
  Its scanout replaces the framebuffer's pixels while a program uses it.
  `?gpu=0` leaves it out.

In browsers with WebGL2 the virtio-gpu device has 3D: OpenGL ES 3.0 through
Mesa's virgl driver in the device, rendered by unkernel's virglrenderer
(wasm) on a WebGL2 context in the page. The renderer loads on the first GL
use. Without WebGL2, or with `?gl=0`, the device is 2D (dumb buffers only).
The system has Mesa 26.1 with the virgl Gallium driver, EGL, GBM and GLES,
and `kmscube` for testing; Mesa has no software fallback driver.

The Screen panel appears while a program uses the display. Its button, or
`?screen=large`, makes it larger. Keys pressed on the focused screen and the
pointer go to the device through evdev (`/dev/input/event*`: keyboard, mouse
and an absolute tablet).

[Emerge](https://github.com/emerge-elixir/emerge) works on the DRM device
with its precompiled `drm_opengl` NIF (`compiled_backends: [drm: [:raster,
:opengl]]`), on OpenGL or on its CPU raster renderer. `examples/emerge_clock`
is an example.

On touch devices, an extra-keys bar (after unkernel's page) appears above
the on-screen keyboard: Esc, Tab, a latching Ctrl that applies to the next
key, ^C, arrows, `| / - ~` and Paste. While the keyboard is up, the page
hides its top bar and device panel so the terminal keeps the room that is
left. `?keys=1` shows the bar always.

`unkernel-hw` (`package/unkernel-hw`, started next to the agent) gives the
device a virtual board, built from the kernel's own drivers:

- a gpio-sim chip, `/dev/gpiochip0`, with lines named `GPIO0` to `GPIO27`.
  circuits_gpio's standard backend uses it unchanged:
  `Circuits.GPIO.open(17, :output)` and `Circuits.GPIO.open("GPIO27", :input)`
  work as on a Raspberry Pi;
- LEDs `ACT` (green) and `PWR` (red) in `/sys/class/leds`, created through
  `/dev/uleds`, for Delux and other LED class users.

The page's Board panel shows the LEDs and every GPIO line a program has
open, with its direction, bias and value. Holding the button of an input line
drives it to its active level (low on a line with a pull-up), and the kernel
delivers edge events, so `set_interrupts/2` and `subscribe/2` work.
`unkernel-hw` talks to the page over vsock port 7101, one JSON object per
line; the protocol is described at the top of
`package/unkernel-hw/src/unkernel-hw.c`.

### Snapshots

The boot page's Snapshots dialog saves the running device in this browser
(IndexedDB): its memory, CPU and device state, plus a copy of the disk
changes it goes with, since a snapshot only fits the disk exactly as it was.
Restoring one reloads the page and continues from that moment, in about a
second. Snapshots saved with other firmware, another kernel build or another
memory size are shown as incompatible. Devices always boot normally unless
a snapshot is restored.

Snapshots fail while a program waits on a GPIO interrupt: the kernel's
interrupt thread does not park yet (hello_gpio).

`mix nerves.unkernel.snapshot` takes a snapshot of a booted disk image
outside the browser. The gallery does not use it.

### Preview of web servers

The boot page's Preview button shows a web server in the device, such as
Phoenix, LiveView or Livebook, in a pane next to the console. The page lists
the TCP ports the device listens on (from `/proc/net/tcp`, every 10 s) and
loads the chosen one. A green dot on the button means a server is up. With
`?preview=1` in the boot page URL, the pane opens when the first server
starts.

The preview needs no network in the device:

- A service worker (`vm-sw.js`, scope `vm/`) answers
  `vm/<id>/<port>/<path>`. It passes each request to the boot page that runs
  device `<id>`. The page calls `vm.fetch()` on the guest's
  `127.0.0.1:<port>` and streams the response back.
- The service worker adds a WebSocket shim (`vm-ws.js`) to HTML documents.
  Its WebSockets reach the page over a BroadcastChannel. The page opens them
  with the SDK's `websocketOver()` over `vm.connect()`.
- Browsers ignore Set-Cookie in responses a service worker builds. The page
  keeps the device's cookies per port instead and sends them with each
  request and WebSocket handshake. A LiveView socket needs the session
  cookie.

`vm-sw.js` and `vm-ws.js` are adapted from unkernel's web page (MIT). Two
SDK patches support them: `0003` exports `websocketOver`, and `0004` keeps
the guest's Set-Cookie values on `fetchOver()` responses.

Limits:

- The preview needs a secure context (https or localhost) for the service
  worker.
- Root-relative links in the device's pages (`/assets/app.js`) work, and so
  do LiveView navigations. A full navigation to a root-relative URL in a new
  tab leaves the preview, because the service worker only relays requests
  from preview documents.
- The device's servers must listen on IPv4: the kernel has no IPv6.

## Using it

Add the system to an app like any other Nerves system. It is not on Hex
yet; use the GitHub repository at a release tag. `mix firmware` downloads
the prebuilt system from the release with that tag.

```elixir
{:nerves_system_unkernel,
 github: "SteffenDE/nerves_system_unkernel", tag: "v0.2.0", runtime: false, targets: :unkernel}
```

Add `:unkernel` to the app's targets (`@all_targets` in the nerves_examples
projects). Building the firmware needs Nerves 2.0, fwup and `mkfs.erofs`
with zstd support (see [Root file system](#root-file-system)).

```sh
MIX_TARGET=unkernel mix firmware
```

The system adds Mix tasks that boot the app's firmware on unkernel. They
need Node.js 24.20 or later and fwup. On first use they install their Node
tools (`priv/host`) into `~/.cache/nerves_system_unkernel`.

```sh
export MIX_TARGET=unkernel
mix nerves.unkernel.run                          # boot in this terminal; Ctrl-] quits
mix nerves.unkernel.check --expect 'REGEX'       # boot headless; succeed when the console matches
mix nerves.unkernel.image -o app.img             # disk image that keeps changes between runs
mix nerves.unkernel.run --firmware app.img       # boot that image
mix nerves.unkernel.serve --host 0.0.0.0         # browser page at http://HOST:8080/
mix nerves.unkernel.pack -o site/app             # compact image for static hosting (app.data, app.json)
mix nerves.unkernel.check --expect 'REGEX' --record reads.json
mix nerves.unkernel.pack -o site/app --boot reads.json
                                                 # the same, with the boot's blocks first (?fetch=lazy)
mix nerves.unkernel.snapshot --firmware app.img --expect 'Interactive Elixir' -o app.snap.gz
                                                 # snapshot of the booted device, for instant starts
```

`mix help nerves.unkernel.run` and the others list all options. The same
tools work without Mix: `node priv/host/boot.mjs` takes the same subcommands.

The browser page needs JSPI: Chrome or Edge 137+, Firefox 153+, or Safari 27+.
It reads the image lazily over HTTP. The prefetch header written by `image`
makes it fetch the boot set in one streamed request. Changes the device makes
to its disk are kept in IndexedDB.

`check --record FILE` writes the disk blocks a boot reads, up to the match
and 10 s after it (`--settle`). `pack --boot FILE` puts these blocks at the
start of the `.data` file. The page streams them first, then fetches the
rest of the file in the background. With `?fetch=lazy`, it fetches the rest
only when the guest reads it. A packed image without `--boot` is downloaded
whole in one request.

For faster boots, start the release with `-mode interactive` instead of
`-mode embedded` in the app's `rel/vm.args.eex`. Embedded mode loads every
module at startup, and the BEAM JIT compiles each one under emulation.

## Example gallery

`example-gallery/` builds projects from
[nerves_examples](https://github.com/nerves-project/nerves_examples) for this
system and publishes them as a static site, where each example boots in the
browser. `example-gallery/examples.exs` lists the examples. hello_gpio and
blinky use the virtual board, and hello_live_view opens in the Preview pane.
The gallery also builds projects from `examples/` in this repository:
emerge_clock draws on the screen with Emerge and Solve.
Examples that need Wi-Fi or a display are not included yet.

```sh
elixir example-gallery/build.exs path/to/nerves_examples _site [NAME...]
```

Examples that use nerves_ssh need a public key in `~/.ssh` to build, and
embed it in their firmware as an authorized key. CI generates a throwaway
key for this. A local build embeds yours.

For each example, `build.exs` adds an `:unkernel` target to a copy of the
project and switches the release to `-mode interactive`. It builds the
firmware, boots it with `mix nerves.unkernel.check --record` and packs it with
`mix nerves.unkernel.pack --boot`. A fwup disk image is about 380 MB, mostly
empty partitions. The packed `.data` file holds only the non-zero blocks,
24 to 40 MB per example, so the site fits GitHub Pages. The boot page
(`priv/host/web/index.html`) keeps the device's writes in IndexedDB.

Gallery links use the lazy mode: the boot page fetches the boot blocks
first and the rest of the `.data` file only when the guest reads it (see
above). An example with `fetch: "full"` in `examples.exs` fetches the rest in
the background instead. `build.exs` then boots each packed example in
Node over a simulated network (`measure-fetch.mjs`), once per mode, and
writes a table of the bytes each mode fetched to the CI job summary.
`GALLERY_MEASURE_FETCH=0` skips this.

## CI

`.github/workflows/ci.yml` builds the system with
`nerves-project/actions-nerves2-package` and then runs a boot test:

1. Build `test/smoke` against the new system artifact. The smoke firmware
   checks the platform, the erofs root and the ext4 `/root`, increments a boot
   counter in `/root`, prints `SMOKE: ok boots=N` and powers off.
2. Run the loader test (`priv/host/test-loader.mjs`).
3. Boot the image twice with `mix nerves.unkernel.check`. The second boot
   must report `boots=2`.
4. Build the example gallery. On pushes to `main`, deploy it to GitHub Pages.

The system build (about 20 minutes) is cached, keyed on the files in the
system's artifact checksum plus `VERSION` and `mix.lock`. A push that only
changes the boot page, the gallery, the mix tasks or docs reuses the cached
archive and goes straight to the boot test and the gallery. Tags always
build.

Tags (`v*`) create a draft GitHub release with the system archive, which
`artifact_sites` in `mix.exs` downloads from.

`mix firmware` needs `mkfs.erofs` with zstd. CI uses `ci/mkfs.erofs`, which
runs Debian trixie's erofs-utils in Docker; the same script works locally.

## Verification

Results from 2026-11-28, on an x86-64 Linux build host.

| Check | Result |
| --- | --- |
| `mix nerves.artifact.build` (Buildroot in Docker) | builds in about 22 minutes; the archive is 173 MB |
| `mix firmware` for `test/smoke` (Nerves 2.0.0-pre.10) | erofs root file system with the zstd flags above |
| `priv/host/test-loader.mjs` | slot selection and fallback after 3 unvalidated boots |
| `boot.mjs check`, first boot | passes in 9.0 s: kernel from the image, erofs root, `/root` formatted as ext4 on first boot |
| `boot.mjs check`, second boot of the same image | passes in 9.0 s with `boots=2`: data in `/root` persists |
| Time to IEx, `-mode interactive`, earlier prototype image | 3.6 s on an iPhone (Safari, over Tailscale HTTPS), 7.5-8.8 s in headless Chrome and about 10 s in Node on the build host |

The boot times include the smoke app's checks and its power-off.

Later results from 2026-11-28, with the kernel built from source:

| Check | Result |
| --- | --- |
| CI run 46166481126 (unkernel `3b71fa563782-efec167f`) | all jobs pass: kernel, system build, boot test, gallery with 7 examples |
| CI with a cached system build | about 6.5 minutes from push to deployed gallery |
| hello_gpio on the live gallery (headless Chrome) | GPIO17 toggles on the Board panel; pressing GPIO27 gives falling and rising interrupts |
| blinky on the live gallery | the ACT LED blinks through `/sys/class/leds` |
| Snapshots (headless Chrome, local server) | a restored device answers in IEx 1.9 s after page load, against 9.5 s for a boot |
| hello_live_view on the live gallery (headless Chrome) | IEx after 21.7 s, port 80 found after 24.4 s, LiveView connected after 26.9 s in the Preview pane |

The boot page's board, screen, snapshots and preview were tested by hand in
headless Chrome. CI does not test them. The extra-keys bar was not tested on
a real phone keyboard.

## Not done yet

- Firmware updates from inside the guest (`fwup -t upgrade` on `/dev/wda`),
  tested end to end.
- Networking. unkernel's SDK has user-mode NAT on Node (`run --net`) and Wisp
  in browsers. Neither is wired into the browser page yet.
- More virtual hardware: I2C and SPI devices.
- Vulkan. unkernel can translate guest Vulkan to WebGPU; the system has no
  Vulkan driver. hello_scenic needs cairo in the system.
- Snapshots of devices that wait on GPIO interrupts. The kernel's interrupt
  threads do not park yet.
- Livebook in the gallery (nerves_livebook). The preview should handle it,
  but it is untested.
- CI tests for the page itself (the GPIO board and the screen). They were
  tested by hand in headless Chrome.
- The SMP kernel (`unkernel-smp.wasm`). Two CPUs did not shorten boot to IEx
  in a Node test.
