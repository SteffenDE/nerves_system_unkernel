import Config

config :nerves, application_sort: [init: [:nerves_runtime]]
config :nerves, :erlinit, update_clock: true

# nerves_system_unkernel's display is a virtio-gpu device with KMS and dumb
# buffers (/dev/dri/card0) and no GPU acceleration: Skia draws on the CPU.
# This selects the precompiled "drm" renderer (DRM output, raster).
config :emerge, compiled_backends: [drm: [:raster]]
