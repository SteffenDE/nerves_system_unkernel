defmodule Mix.Tasks.Nerves.Unkernel.Serve do
  @shortdoc "Serve a browser page that boots the app's firmware"
  @moduledoc """
  Serve a web page that boots the app's firmware in the browser.

      MIX_TARGET=unkernel mix nerves.unkernel.serve --port 8080

  Open the printed URL in Chrome or Edge 137+, Firefox 153+, or Safari 27+.
  The page reads the disk image lazily over HTTP and keeps the device's
  changes in IndexedDB. Stop the server with Ctrl-C.

  ## Options

    * `--host ADDR` - address to listen on (default 127.0.0.1)
    * `--port N` - default 8080
    * `--log` - log requests
    * `--firmware PATH` - a .fw file or disk image (default: the app's firmware)
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("serve", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.serve")
  end
end
