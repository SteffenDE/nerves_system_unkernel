defmodule Smoke.MixProject do
  use Mix.Project

  # Smoke test firmware for nerves_system_unkernel. On boot it checks the
  # system, prints one "SMOKE: ..." line on the console and powers off.
  # host/boot.mjs check waits for that line.

  def project do
    [
      app: :smoke,
      version: "0.1.0",
      elixir: "~> 1.17",
      archives: [nerves_bootstrap: "~> 1.13"],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [smoke: release()]
    ]
  end

  def cli do
    [preferred_targets: [run: :host, test: :host]]
  end

  def application do
    [mod: {Smoke.Application, []}, extra_applications: [:logger]]
  end

  defp deps do
    [
      {:nerves, "~> 2.0.0-pre.5", runtime: false},
      {:nerves_runtime, "~> 0.13.0", targets: :unkernel},
      {:nerves_system_unkernel,
       path: "../..", runtime: false, targets: :unkernel, nerves: [compile: true]}
    ]
  end

  def release do
    [
      overwrite: true,
      cookie: "smoke_cookie",
      include_erts: &Nerves.erts/0,
      steps: [&Nerves.init_release/1, :assemble],
      strip_beams: Mix.env() == :prod or [keep: ["Docs"]]
    ]
  end
end
