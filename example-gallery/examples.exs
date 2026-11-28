# The nerves_examples projects in the gallery, in display order.
#
#   name         directory in nerves_examples
#   ready        regex for the console output that shows the example booted
#                (build.exs checks each firmware with mix nerves.unkernel.check)
#
# Examples that need hardware (blinky, hello_gpio, hello_wifi, hello_scenic)
# are left out until unkernel has simulated devices for them.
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
  }
]
