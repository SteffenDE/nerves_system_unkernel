# nerves_unkernel

Virtual hardware for Nerves devices that run on
[nerves_system_unkernel](../README.md), Linux compiled to WebAssembly. The
host page (or any program using unkernel's SDK) shows the hardware and lets
you interact with it.

**Status: prototype.** It currently provides virtual GPIO.

## Virtual GPIO

A `Circuits.GPIO` backend with 64 lines (`"GPIO0"` to `"GPIO63"`) on the
controller `"unkernel-gpio"`. The boot page in `priv/host/web/index.html`
shows an LED for each output and a push button for each input. Pressing a
button drives the input to its active level: 0 on a `:pullup` line,
otherwise 1. Interrupts (`set_interrupts/3`) and subscriptions
(`subscribe/2`) fire on those changes.

Add the library and select the backend for the `:unkernel` target:

```elixir
# mix.exs
{:nerves_unkernel, path: "path/to/nerves_system_unkernel/nerves_unkernel", targets: :unkernel}

# config/target.exs (or a config only for MIX_TARGET=unkernel)
config :circuits_gpio, default_backend: NervesUnkernel.GPIO.Backend
```

Code that uses `Circuits.GPIO` runs unchanged:

```elixir
{:ok, led} = Circuits.GPIO.open(17, :output)
Circuits.GPIO.write(led, 1)

{:ok, button} = Circuits.GPIO.open("GPIO27", :input)
:ok = Circuits.GPIO.set_pull_mode(button, :pullup)
:ok = Circuits.GPIO.set_interrupts(button, :both)
# {:circuits_gpio, "GPIO27", timestamp, 0} when the button is pressed
```

Groups of lines (`open/3` with a list of specs) are not supported.

## How it connects

`NervesUnkernel.HostLink` runs unkernel's `kwbox vsock connect 7100`, which
nerves_system_unkernel installs as `/usr/bin/kwbox`. The host listens on
vsock port 7100. Messages are JSON objects, one per line:

| Direction | Message |
| --- | --- |
| host to guest | `{"type": "hello"}` when the host accepts the connection |
| guest to host | `{"type": "gpio", "op": "state", "lines": [LINE, ...]}` after `hello` |
| guest to host | `{"type": "gpio", "op": "line", "line": LINE}` on every change |
| host to guest | `{"type": "gpio", "op": "press" \| "release", "line": N}` |

`LINE` is `{"line", "label", "direction", "value", "pull", "consumer"}`.
A closed line has `"direction": null`.

Without a host listening, for example with `mix nerves.unkernel.run` in a
terminal, the connection is retried with a delay that grows to 10 seconds.

## Tests

```sh
mix test
```

The tests run on the host. They send host messages to the GPIO server
directly.
