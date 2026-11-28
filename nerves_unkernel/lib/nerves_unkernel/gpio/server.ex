defmodule NervesUnkernel.GPIO.Server do
  @moduledoc false
  # State of the virtual GPIO lines, shared with the host page through
  # NervesUnkernel.HostLink.
  #
  # Guest -> host: {"type": "gpio", "op": "state", "lines": [...]} after the
  #   host connects, and {"type": "gpio", "op": "line", "line": {...}} on
  #   every change. A line is {"line", "label", "direction", "value", "pull",
  #   "consumer"}; a closed line has "direction": null.
  # Host -> guest: {"type": "gpio", "op": "press" | "release", "line": N}.
  use GenServer

  alias NervesUnkernel.GPIO.{Backend, Handle}
  alias NervesUnkernel.HostLink

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def open(line, spec, direction, options),
    do: GenServer.call(__MODULE__, {:open, line, spec, direction, options, self()})

  def status(line), do: GenServer.call(__MODULE__, {:status, line})
  def read(line), do: GenServer.call(__MODULE__, {:read, line})
  def write(line, ref, value), do: GenServer.call(__MODULE__, {:write, line, ref, value})
  def set_direction(line, ref, dir), do: GenServer.call(__MODULE__, {:set_direction, line, ref, dir})
  def set_pull_mode(line, ref, mode), do: GenServer.call(__MODULE__, {:set_pull_mode, line, ref, mode})
  def close(line, ref), do: GenServer.call(__MODULE__, {:close, line, ref})
  def force_close(line), do: GenServer.call(__MODULE__, {:force_close, line})

  def set_interrupts(line, ref, trigger, receiver),
    do: GenServer.call(__MODULE__, {:set_interrupts, line, ref, trigger, receiver})

  def subscribe(line, ref, trigger, receiver, tag),
    do: GenServer.call(__MODULE__, {:subscribe, line, ref, trigger, receiver, tag})

  def unsubscribe(line, ref), do: GenServer.call(__MODULE__, {:unsubscribe, line, ref})

  @impl GenServer
  def init(_opts) do
    HostLink.subscribe("gpio")
    {:ok, %{lines: %{}, pressed: MapSet.new()}}
  end

  @impl GenServer
  def handle_call({:open, line, spec, direction, options, owner}, _from, state) do
    if Map.has_key?(state.lines, line) do
      {:reply, {:error, :already_open}, state}
    else
      ref = make_ref()
      pull = Keyword.get(options, :pull_mode, :not_set)

      entry = %{
        ref: ref,
        spec: spec,
        owner: owner,
        monitor: Process.monitor(owner),
        direction: direction,
        pull: pull,
        value: 0,
        interrupt: nil,
        subscription: nil
      }

      entry =
        if direction == :output,
          do: %{entry | value: Keyword.get(options, :initial_value, 0)},
          else: %{entry | value: input_value(state, line, pull)}

      state = put_in(state.lines[line], entry)
      publish(line, entry)
      {:reply, {:ok, %Handle{line: line, ref: ref}}, state}
    end
  end

  def handle_call({:status, line}, _from, state) do
    reply =
      case state.lines[line] do
        nil -> {:ok, %{consumer: "", direction: :input, pull_mode: :not_set}}
        e -> {:ok, %{consumer: consumer(e), direction: e.direction, pull_mode: e.pull}}
      end

    {:reply, reply, state}
  end

  def handle_call({:read, line}, _from, state) do
    {:reply, get_in(state.lines, [line, :value]) || 0, state}
  end

  def handle_call({:write, line, ref, value}, _from, state) do
    with_line(state, line, ref, fn e ->
      if e.direction == :output, do: change(state, line, e, value), else: {:error, :not_output}
    end)
  end

  def handle_call({:set_direction, line, ref, direction}, _from, state) do
    with_line(state, line, ref, fn e ->
      value = if direction == :input, do: input_value(state, line, e.pull), else: e.value
      update(state, line, %{e | direction: direction, value: value})
    end)
  end

  def handle_call({:set_pull_mode, line, ref, pull}, _from, state) do
    with_line(state, line, ref, fn e ->
      e = %{e | pull: pull}

      if e.direction == :input,
        do: change(state, line, e, input_value(state, line, pull)),
        else: update(state, line, e)
    end)
  end

  def handle_call({:set_interrupts, line, ref, trigger, receiver}, _from, state) do
    with_line(state, line, ref, fn e ->
      interrupt = if trigger == :none, do: nil, else: {trigger, receiver}
      update(state, line, %{e | interrupt: interrupt})
    end)
  end

  def handle_call({:subscribe, line, ref, trigger, receiver, tag}, _from, state) do
    case state.lines[line] do
      %{ref: ^ref} = e ->
        state = put_in(state.lines[line], %{e | subscription: {trigger, receiver, tag}})
        {:reply, {:ok, tag}, state}

      _ ->
        {:reply, {:error, :closed}, state}
    end
  end

  def handle_call({:unsubscribe, line, ref}, _from, state) do
    with_line(state, line, ref, fn e -> update(state, line, %{e | subscription: nil}) end)
  end

  def handle_call({:close, line, ref}, _from, state) do
    case state.lines[line] do
      %{ref: ^ref} = e -> {:reply, :ok, remove(state, line, e)}
      _ -> {:reply, :ok, state}
    end
  end

  def handle_call({:force_close, line}, _from, state) do
    case state.lines[line] do
      nil -> {:reply, :ok, state}
      e -> {:reply, :ok, remove(state, line, e)}
    end
  end

  @impl GenServer
  def handle_info({HostLink, :connected}, state) do
    lines = for {line, e} <- Enum.sort(state.lines), do: describe(line, e)
    HostLink.send_message(%{"type" => "gpio", "op" => "state", "lines" => lines})
    {:noreply, state}
  end

  def handle_info({HostLink, %{"op" => op, "line" => line}}, state) when op in ["press", "release"] do
    pressed =
      if op == "press", do: MapSet.put(state.pressed, line), else: MapSet.delete(state.pressed, line)

    state = %{state | pressed: pressed}

    case state.lines[line] do
      %{direction: :input} = e ->
        {_, state} = change(state, line, e, input_value(state, line, e.pull))
        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({HostLink, _other}, state), do: {:noreply, state}

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case Enum.find(state.lines, fn {_line, e} -> e.monitor == monitor end) do
      {line, e} -> {:noreply, remove(state, line, e)}
      nil -> {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Run fun on an open line; fun returns {reply, state} or an error tuple.
  defp with_line(state, line, ref, fun) do
    case state.lines[line] do
      %{ref: ^ref} = e ->
        case fun.(e) do
          {:error, _} = error -> {:reply, error, state}
          {reply, new_state} -> {:reply, reply, new_state}
        end

      _ ->
        {:reply, {:error, :closed}, state}
    end
  end

  defp update(state, line, e) do
    state = put_in(state.lines[line], e)
    publish(line, e)
    {:ok, state}
  end

  # Set a line's value, notify interrupt receivers and the host.
  defp change(state, line, e, value) do
    previous = e.value
    {:ok, state} = update(state, line, %{e | value: value})
    if value != previous, do: notify(e, value, previous)
    {:ok, state}
  end

  defp notify(e, value, previous) do
    timestamp = System.monotonic_time(:nanosecond)

    with {trigger, receiver} <- e.interrupt, true <- fires?(trigger, value) do
      send(receiver, {:circuits_gpio, e.spec, timestamp, value})
    end

    with {trigger, receiver, tag} <- e.subscription, true <- fires?(trigger, value) do
      send(receiver, {:circuits_gpio, %{ref: tag, timestamp: timestamp, value: value, previous_value: previous}})
    end

    :ok
  end

  defp fires?(:both, _value), do: true
  defp fires?(:rising, value), do: value == 1
  defp fires?(:falling, value), do: value == 0
  defp fires?(_trigger, _value), do: false

  defp remove(state, line, e) do
    Process.demonitor(e.monitor, [:flush])
    HostLink.send_message(%{"type" => "gpio", "op" => "line", "line" => closed(line)})
    %{state | lines: Map.delete(state.lines, line)}
  end

  # A pressed button drives an input to its active level.
  defp input_value(state, line, pull) do
    pressed = MapSet.member?(state.pressed, line)

    case pull do
      :pullup -> if pressed, do: 0, else: 1
      _ -> if pressed, do: 1, else: 0
    end
  end

  defp publish(line, e),
    do: HostLink.send_message(%{"type" => "gpio", "op" => "line", "line" => describe(line, e)})

  defp describe(line, e) do
    %{
      "line" => line,
      "label" => "GPIO#{line}",
      "direction" => Atom.to_string(e.direction),
      "value" => e.value,
      "pull" => Atom.to_string(e.pull),
      "consumer" => consumer(e)
    }
  end

  defp closed(line),
    do: %{"line" => line, "label" => "GPIO#{line}", "direction" => nil, "value" => 0, "pull" => nil, "consumer" => ""}

  defp consumer(e), do: inspect(e.owner)

  @doc false
  def controller(), do: Backend.controller()
end
