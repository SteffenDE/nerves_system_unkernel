defmodule EmergeClock.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {EmergeClock.State, name: EmergeClock.State},
      EmergeClock.View
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: EmergeClock.Supervisor)
  end
end
