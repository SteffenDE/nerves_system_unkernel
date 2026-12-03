defmodule Mix.Tasks.Nerves.Unkernel.Check do
  @shortdoc "Boot the app's firmware headless and wait for console output"
  @moduledoc """
  Boot the app's firmware on unkernel without a terminal and succeed once
  the console output matches a regular expression. Useful in CI.

      MIX_TARGET=unkernel mix nerves.unkernel.check --expect 'Interactive Elixir'

  The task fails if `--fail` matches first, on timeout, or if the guest
  exits before a match.

  ## Options

    * `--expect REGEX` - required
    * `--fail REGEX` - fail as soon as this matches
    * `--timeout SECONDS` - default 300
    * `--quiet` - do not print the console
    * `--record FILE` - write the disk blocks the boot read to FILE, for
      `mix nerves.unkernel.pack --boot`. Recording continues `--settle`
      seconds (default 10) after the match. The guest gets the boot page's
      display and GPU, so it reads what it reads on the page.
    * `--firmware PATH`, `--mem MIB`, `--net`, `--snapshot`, `--append ARGS` -
      as for `mix nerves.unkernel.run`
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("check", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.check")
  end
end
