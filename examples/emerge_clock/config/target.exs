import Config

config :nerves, application_sort: [init: [:nerves_runtime]]
config :nerves, :erlinit, update_clock: true

# nerves_system_unkernel's display is a virtio-gpu device (/dev/dri/card0).
# In a browser with WebGL2 it has 3D: Mesa's virgl driver in the device,
# rendered by the page on WebGL2. Otherwise it is KMS with dumb buffers.
# This selects the precompiled "drm_opengl" renderer, which also has the CPU
# raster renderer; EmergeClock.View picks one at runtime.
config :emerge, compiled_backends: [drm: [:raster, :opengl]]
