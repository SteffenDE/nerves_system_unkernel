defmodule Smoke.Application do
  @moduledoc false
  use Application

  @target Mix.target()

  def start(_type, _args) do
    children =
      if @target == :host, do: [], else: [{Task, &Smoke.run/0}]

    Supervisor.start_link(children, strategy: :one_for_one, name: Smoke.Supervisor)
  end
end
