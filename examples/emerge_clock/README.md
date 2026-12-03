# Emerge Clock

A clock drawn with [Emerge](https://github.com/emerge-elixir/emerge) on
nerves_system_unkernel's display. State lives in a
[Solve](https://github.com/emerge-elixir/solve) app:

- `:clock` ticks at each full second;
- `:settings` switches between 24-hour and 12-hour time and between a dark
  and a light theme. The two buttons on the screen send its events.

The analog dial uses plain Emerge elements. Each tick mark and hand is a bar
inside a square as large as the dial; `Transform.rotate/1` turns the square
around its center.

## How it draws

The boot page gives the device a virtio-gpu device, `/dev/dri/card0`.
`config/target.exs` selects Emerge's precompiled `drm_opengl` NIF, which has
both renderers:

```elixir
config :emerge, compiled_backends: [drm: [:raster, :opengl]]
```

- **OpenGL**: in a browser with WebGL2 the device has 3D. Skia draws with
  OpenGL ES through Mesa's virgl driver, and the page renders the commands
  on WebGL2. The second hand sweeps: each tick animates it to the next
  second (`Animation.change/3`).
- **CPU raster**: without WebGL2, or with `?gl=0`, the device has only dumb
  buffers. Skia draws on the emulated CPU and the second hand jumps once a
  second.

Emerge's DRM output does not fall back from OpenGL by itself, so
`EmergeClock.View` picks the renderer at mount: OpenGL if the kernel log
says the device has virgl (`[drm] features: +virgl`). The screen names the
renderer in use. Emerge reads the page's keyboard, mouse and tablet through
its bundled libinput.

## Build and run

The project builds against this repository's system (`../..`, or
`NERVES_SYSTEM_UNKERNEL_PATH`).

```sh
export MIX_TARGET=unkernel
mix deps.get
mix firmware
mix nerves.unkernel.serve      # open the printed URL; add ?screen=large
```

`mix nerves.unkernel.run` boots it in a terminal, without a screen.

On the host (`MIX_TARGET=host`), the view opens a window instead.
