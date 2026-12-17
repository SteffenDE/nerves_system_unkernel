# Changelog

## v0.3.0

- unkernel updated to d972500 (past 0.3.0-261211): Linux 7.3.8, a faster
  JIT, lz4 erofs and squashfs that read back, and the GL and Vulkan host
  assets from 0.3.0-261211-8c60aa6. Upstream's kernel patches are now applied
  from a `series` file, so the IRQ descriptor patch is listed there. The
  host tools need Node.js 24.20 or later (JSPI on by default).
- The SDK built with the kernel takes unkernel's own version
  (`0.3.0-nerves.<key>`) instead of a fixed 0.2.0.
- Boot page: a virtio-gpu device (`/dev/dri/card0`, KMS with dumb buffers)
  besides `/dev/fb0`; `?gpu=0` leaves it out. The Screen panel can be made
  larger (button, or `?screen=large`).
- Boot page: fixed pointer positions on the screen. They were sent in the
  wrong unit, so every absolute position ended at the bottom-right corner.
- Guest OpenGL ES 3.0: Mesa 26.1 (virgl Gallium driver, EGL, GBM, GLES)
  and kmscube in the system; the boot page enables unkernel's virgl renderer
  on WebGL2 (`?gl=0` leaves it out) and shows GL scanouts. The root file
  system grows by about 20 MB uncompressed (4 MB compressed), most of it
  `libgallium`.
- `examples/emerge_clock`: a clock drawn with Emerge and Solve, on OpenGL
  through virgl when the page has WebGL2 (the second hand sweeps), else on
  Skia's CPU renderer through KMS. The gallery builds examples from
  `examples/` too, and shows emerge_clock with the large screen.
- Lazy downloads of packed images: `check --record FILE` writes the disk
  blocks a boot reads, `pack --boot FILE` puts them first in the `.data` file
  (extent index version 2), and the boot page with `?fetch=lazy` streams only
  those and fetches the rest with Range requests when the guest reads it.
  Without `?fetch=lazy`, the rest follows in the background. The gallery
  records and packs every example this way, links them in the lazy mode
  (`fetch: "full"` in examples.exs opts out), and compares both modes in the
  CI job summary. In CI, lazy mode fetched 39-48% less with the same boot
  times.
- Boot page: the full download of a packed image never worked in Chrome on
  GitHub Pages. After the first Range request, the plain GET of the whole
  file came back from the cache cut off after 256 KiB, and the page read
  everything in small lazy pieces. Images packed with `--boot` now use only
  Range requests.
- emerge_clock shows AM/PM in 12-hour mode. The label did not fit next to
  the dial before.

## v0.2.0

- Build unkernel from the `unkernel` submodule with `unkernel-patches/`
  (scripts/unkernel.sh), pinned by `unkernel.lock`. The kernel adds a
  software watchdog (`/dev/watchdog0` for nerves_heart), the LED class with
  `/dev/uleds`, and gpiolib with gpio-sim. The host tools use the SDK built
  from the same commit.
- Virtual board through the kernel's own drivers (`unkernel-hw`): a gpio-sim
  chip with lines GPIO0..GPIO27 for circuits_gpio's standard backend, and
  LEDs ACT and PWR in /sys/class/leds. The boot page shows them and drives
  inputs. Kernel patch: IRQ descriptors for software interrupt domains, so
  edge events on gpio-sim lines work.
- Breaking: removed the `nerves_unkernel` library; its custom GPIO backend
  is no longer needed. Apps use circuits_gpio's standard backend.
- Gallery: hello_gpio runs unmodified; blinky and hello_live_view added.
  Examples can set the Mix environment, run host steps before the firmware
  (Phoenix's assets.deploy) and replace text in project files.
- Snapshots: the boot page's Snapshots dialog saves the running device in
  the browser and restores saved states. `mix nerves.unkernel.snapshot`
  takes snapshots of disk images outside the browser.
- Boot page: the terminal's last row is no longer cut off.
- Boot page: icon-only toolbar buttons and a shorter brand on phones (no
  horizontal scrolling).
- Boot page: an extra-keys bar for on-screen keyboards (Esc, Tab, Ctrl,
  ^C, arrows, symbols, Paste), after unkernel's page.
- Boot page: Preview of web servers in the device, tested with Phoenix
  LiveView. A service worker relays `vm/<id>/<port>/` to the guest's
  127.0.0.1:<port> through `vm.fetch()`, and a WebSocket shim carries the
  page's sockets over `vm.connect()`. The page keeps the device's cookies
  itself. SDK patches: export `websocketOver`, and keep Set-Cookie values on
  `fetchOver()` responses.
- CI reuses the system build when its inputs did not change, so pushes
  that only change the page, the gallery or docs deploy in minutes.

## v0.1.0

First release. A Nerves system for unkernel: Linux 7.3 compiled to
WebAssembly, with an aarch64 CPU emulator that runs the Nerves user space.
Firmware boots in browsers with JSPI and in Node 24.

- Buildroot system without a kernel build. The pinned unkernel release
  kernel (v0.2.0-261127-3b71fa5) ships in the firmware, in A/B kernel slots.
- erofs (zstd) root file systems by default (Nerves 2.0 `rootfs_type`).
- Host boot loader with A/B slot selection and boot counting.
- unkernel's guest agent (`kwbox tty serve`) for the SDK's exec, spawn,
  connect and fetch.
- `mix nerves.unkernel.run`, `check`, `image`, `pack` and `serve`.
- `nerves_unkernel` library with virtual GPIO (Circuits.GPIO backend).
- Boot page with a screen (`/dev/fb0`, keyboard and pointer) and a GPIO
  board; example gallery on GitHub Pages.
