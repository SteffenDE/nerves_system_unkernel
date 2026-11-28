defmodule Mix.Tasks.Nerves.Unkernel.Snapshot do
  @shortdoc "Snapshot a booted device for instant starts on the boot page"
  @moduledoc """
  Boot a disk image in place, snapshot the running device once the console
  matches a regular expression, and write the snapshot gzipped. The boot
  page restores it instead of booting (a start in about a second).

      MIX_TARGET=unkernel mix nerves.unkernel.image -o app.img
      MIX_TARGET=unkernel mix nerves.unkernel.snapshot --firmware app.img \\
        --expect 'Interactive Elixir' -o app.snap.gz
      MIX_TARGET=unkernel mix nerves.unkernel.pack --firmware app.img -o site/app

  The snapshot only fits the disk as it was at the snapshot, so pack the same
  image afterwards (it now holds the first boot's writes) and serve both
  together. The device gets the boot page's devices (a 640x480 display) and
  512 MiB of memory unless `--mem` says otherwise; the page must use the same.

  Snapshots fail while a program waits on a GPIO interrupt (the kernel's
  interrupt thread does not park yet).

  ## Options

    * `--firmware PATH` - the disk image (required; not a .fw)
    * `--expect REGEX` - required: the console output to snapshot at
    * `-o PATH` - the snapshot file to write (required)
    * `--settle SECONDS` - wait after the match (default 4)
    * `--mem MIB` - guest memory (default 512)
    * `--cpus N` - CPUs (default 1); the snapshot resumes only on as many
    * `--timeout SECONDS` - default 300
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    if "--firmware" not in args, do: Mix.raise("nerves.unkernel.snapshot needs --firmware DISK_IMAGE")

    NervesSystemUnkernel.Host.run("snapshot", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.snapshot")
  end
end
