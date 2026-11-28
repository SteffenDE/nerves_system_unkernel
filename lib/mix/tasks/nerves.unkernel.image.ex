defmodule Mix.Tasks.Nerves.Unkernel.Image do
  @shortdoc "Write the app's firmware to a disk image for unkernel"
  @moduledoc """
  Write the app's firmware to a disk image with fwup, and add unkernel's
  prefetch header so HTTP hosts fetch everything a boot reads in one request.

      MIX_TARGET=unkernel mix nerves.unkernel.image -o app.img

  The image keeps the device's changes (for example /root) when it is booted
  with `mix nerves.unkernel.run --firmware app.img`.

  ## Options

    * `-o PATH` - the disk image to write (required)
    * `--firmware PATH` - the .fw file (default: the app's firmware)
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("image", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.image")
  end
end
