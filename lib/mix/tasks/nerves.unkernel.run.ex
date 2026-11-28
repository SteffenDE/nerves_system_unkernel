defmodule Mix.Tasks.Nerves.Unkernel.Run do
  @shortdoc "Boot the app's firmware on unkernel in this terminal"
  @moduledoc """
  Boot the app's firmware on unkernel (Linux on WebAssembly) in Node, with
  the console on this terminal. Ctrl-] quits.

      MIX_TARGET=unkernel mix firmware
      MIX_TARGET=unkernel mix nerves.unkernel.run

  A .fw file is written to a temporary disk image first, so every run starts
  from a fresh disk. Pass a disk image from `mix nerves.unkernel.image` to
  keep changes between runs.

  ## Options

    * `--firmware PATH` - a .fw file or disk image (default: the app's firmware)
    * `--mem MIB` - guest memory (default 512)
    * `--cpus N` - CPUs for the SMP kernel, each in a thread of its own
      (default 1)
    * `--net` - give the guest network access through the host's sockets
    * `--snapshot` - keep writes to a disk image in memory
    * `--append ARGS` - extra kernel command line arguments
    * `--kernel PATH` - boot this unkernel bundle instead of the image's kernel

  Requires Node.js 24 or later and fwup.
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("run", args, tty: true)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.run")
  end
end
