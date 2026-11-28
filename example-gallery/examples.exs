# The nerves_examples projects in the gallery, in display order.
#
#   name         directory in nerves_examples
#   ready        regex for the console output that shows the example booted
#                (build.exs checks each firmware with mix nerves.unkernel.check)
#
#   extra_deps   dependencies to add ("@REPO@" is this repository)
#   target_config  appended to the example's config/target.exs
#
# hello_gpio uses nerves_unkernel's virtual GPIO, shown on the boot page.
# Examples that need other hardware (blinky's LEDs, hello_wifi, hello_scenic's
# display stack) are left out for now.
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
    ready: "LFE Shell|Interactive Elixir|Eshell V"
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
      "circuits_gpio on virtual GPIO: GPIO17 blinks an LED on the page, the GPIO27 button triggers interrupts.",
    ready: "Interactive Elixir",
    extra_deps: [~s({:nerves_unkernel, path: "@REPO@/nerves_unkernel", targets: :unkernel})],
    target_config: "config :circuits_gpio, default_backend: NervesUnkernel.GPIO.Backend\n"
  }
]
