defmodule EmergeClock.State do
  @moduledoc """
  The clock's Solve application: `:clock` ticks once per second, `:settings`
  holds what the buttons change. The view only reads them and sends events.
  """
  use Solve

  @impl Solve
  def controllers do
    [
      controller!(name: :clock, module: EmergeClock.Clock),
      controller!(name: :settings, module: EmergeClock.Settings)
    ]
  end
end

defmodule EmergeClock.Clock do
  @moduledoc "The current time, updated at each full second."
  use Solve.Controller

  @impl Solve.Controller
  def init(_params, _dependencies) do
    schedule_tick()
    %{now: now()}
  end

  def handle_info(:tick, state) do
    schedule_tick()
    %{state | now: now()}
  end

  defp now, do: NaiveDateTime.local_now()

  # Tick just after the next second starts, so the display does not drift.
  defp schedule_tick do
    ms = 1000 - rem(System.os_time(:millisecond), 1000)
    Process.send_after(self(), :tick, ms + 5)
  end
end

defmodule EmergeClock.Settings do
  @moduledoc "Display settings: 12 or 24 hour time, and the color theme."
  use Solve.Controller, events: [:toggle_format, :toggle_theme]

  @impl Solve.Controller
  def init(_params, _dependencies), do: %{format: :h24, theme: :dark}

  def toggle_format(_payload, %{format: :h24} = state), do: %{state | format: :h12}
  def toggle_format(_payload, state), do: %{state | format: :h24}

  def toggle_theme(_payload, %{theme: :dark} = state), do: %{state | theme: :light}
  def toggle_theme(_payload, state), do: %{state | theme: :dark}
end
