defmodule NervesUnkernel.MixProject do
  use Mix.Project

  def project do
    [
      app: :nerves_unkernel,
      version: "0.1.0-dev",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "Virtual hardware for Nerves devices running on nerves_system_unkernel",
      docs: [main: "readme", extras: ["README.md"]]
    ]
  end

  def application do
    [extra_applications: [:logger], mod: {NervesUnkernel.Application, []}]
  end

  defp deps do
    [{:circuits_gpio, "~> 2.1"}]
  end
end
