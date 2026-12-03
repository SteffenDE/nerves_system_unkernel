defmodule Mix.Tasks.Nerves.Unkernel.Pack do
  @shortdoc "Write a compact disk image for static web hosting"
  @moduledoc """
  Write the app's firmware as a compact image for static hosting, such as
  GitHub Pages: NAME.data holds the disk's non-zero blocks and NAME.json
  says where they go. A fwup disk image is mostly empty partitions, so the
  .data file is about the size of the root file system plus the kernel.

      MIX_TARGET=unkernel mix nerves.unkernel.pack -o site/app

  The browser page in `priv/host/web/index.html` boots it with
  `?extents=app`.

  With `--boot`, the blocks of a boot read set (`mix nerves.unkernel.check
  --record`) come first in NAME.data. The page can then fetch only those at
  boot and the rest when the guest reads it (`?extents=app&fetch=lazy`).

  ## Options

    * `-o NAME` - output path without extension (required)
    * `--boot FILE` - a boot read set from `mix nerves.unkernel.check --record`
    * `--firmware PATH` - a .fw file or disk image (default: the app's firmware)
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("pack", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.pack")
  end
end
