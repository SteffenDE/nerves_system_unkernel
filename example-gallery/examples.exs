# The nerves_examples projects in the gallery, in display order.
#
#   name         directory in nerves_examples
#   ready        regex for the console output that shows the example booted
#                (build.exs checks each firmware with mix nerves.unkernel.check)
#
#   extra_deps   dependencies to add ("@REPO@" is this repository)
#   target_config  appended to the example's config/target.exs
#   extra_files  files to add, relative to the project
#
# hello_gpio and blinky use the system's virtual board (unkernel-hw): a
# gpio-sim chip and LEDs, shown on the boot page. Examples that need other
# hardware (hello_wifi, hello_scenic's display stack) are left out for now.
[
  %{
    name: "minimal",
    title: "Minimal",
    language: "Elixir",
    description: "The smallest Nerves app: an IEx prompt and nerves_runtime.",
    ready: "Interactive Elixir"
  },
  %{
    name: "hello_erlang",
    title: "Hello Erlang",
    language: "Erlang",
    description: "A Nerves project written in Erlang, with the Erlang shell on the console.",
    ready: "Eshell V"
  },
  %{
    name: "hello_lfe",
    title: "Hello LFE",
    language: "LFE",
    description: "A Nerves project written in Lisp Flavoured Erlang.",
    ready: "LFE v|lfe> "
  },
  %{
    name: "hello_sqlite",
    title: "Hello SQLite",
    language: "Elixir",
    description: "Ecto with SQLite: a NIF cross-compiled for the device, a database in /root.",
    ready: "Interactive Elixir"
  },
  %{
    name: "hello_gpio",
    title: "Hello GPIO",
    language: "Elixir",
    description:
      "circuits_gpio, unchanged: GPIO17 blinks on the page's board, the GPIO27 button triggers interrupts.",
    ready: "Interactive Elixir"
  },
  %{
    name: "blinky",
    title: "Blinky",
    language: "Elixir",
    description: "Delux blinks the board's ACT LED through /sys/class/leds, like on a Raspberry Pi.",
    ready: "Interactive Elixir",
    extra_files: %{
      "config/unkernel.exs" => """
      import Config

      # nerves_system_unkernel's board has LEDs ACT (green) and PWR (red), like a Raspberry Pi.
      config :blinky, indicators: %{default: %{green: "ACT"}}
      """
    }
  }
]
