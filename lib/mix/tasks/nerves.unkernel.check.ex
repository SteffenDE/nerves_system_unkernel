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
    * `--firmware PATH`, `--mem MIB`, `--cpus N`, `--net`, `--snapshot`,
      `--append ARGS`, `--kernel PATH` - as for `mix nerves.unkernel.run`
  """
  use Mix.Task

  @impl Mix.Task
  def run(args) do
    NervesSystemUnkernel.Host.run("check", args)
    |> NervesSystemUnkernel.Host.ok!("nerves.unkernel.check")
  end
end
