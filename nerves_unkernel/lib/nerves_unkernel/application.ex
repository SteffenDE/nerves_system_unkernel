defmodule NervesUnkernel.Application do
  @moduledoc false
  use Application

  @impl Application
  def start(_type, _args) do
    children = [
      NervesUnkernel.HostLink,
      NervesUnkernel.GPIO.Server
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: NervesUnkernel.Supervisor)
  end
end
