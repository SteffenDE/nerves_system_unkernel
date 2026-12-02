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

The boot page gives the device a virtio-gpu device: `/dev/dri/card0` with
KMS and dumb buffers, without GPU acceleration. Emerge's DRM output with the
raster renderer fits it, so `config/target.exs` selects the precompiled
`drm` NIF:

```elixir
config :emerge, compiled_backends: [drm: [:raster]]
```

Skia draws each frame on the (emulated) CPU, and the page shows the scanout
on its Screen panel. Emerge reads the page's keyboard, mouse and tablet
through its bundled libinput.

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
