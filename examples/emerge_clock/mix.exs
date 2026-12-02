defmodule EmergeClock.MixProject do
  use Mix.Project

  @app :emerge_clock
  @version "0.1.0"
  @all_targets [:unkernel]

  def project do
    [
      app: @app,
      version: @version,
      elixir: "~> 1.19",
      archives: [nerves_bootstrap: "~> 1.13"],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [{@app, release()}]
    ]
  end

  def cli do
    [preferred_targets: [run: :host, test: :host]]
  end

  def application do
    [
      mod: {EmergeClock.Application, []},
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:nerves, "~> 2.0.0-pre.5", runtime: false},
      {:emerge, "~> 0.5.1"},
      {:solve, "~> 0.3.3"},
      {:nerves_runtime, "~> 0.13.0", targets: @all_targets},
      {:nerves_system_unkernel,
       path: system_path(), runtime: false, targets: :unkernel, nerves: [compile: true]}
    ]
  end

  # This example lives in nerves_system_unkernel's repository and builds
  # against that checkout. NERVES_SYSTEM_UNKERNEL_PATH points elsewhere.
  defp system_path do
    System.get_env("NERVES_SYSTEM_UNKERNEL_PATH") || Path.expand("../..", __DIR__)
  end

  def release do
    [
      overwrite: true,
      cookie: "#{@app}_cookie",
      include_erts: &Nerves.erts/0,
      steps: [&Nerves.init_release/1, :assemble],
      strip_beams: Mix.env() == :prod or [keep: ["Docs"]]
    ]
  end
end
