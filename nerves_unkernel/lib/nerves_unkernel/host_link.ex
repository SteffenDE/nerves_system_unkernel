defmodule NervesUnkernel.HostLink do
  @moduledoc """
  The connection to the host page or program over vsock.

  unkernel's `kwbox vsock connect PORT` pipes stdin and stdout to a vsock
  connection to the host (CID 2). Messages are JSON objects, one per line,
  each with a `"type"`. The host sends `{"type": "hello"}` when it accepts the
  connection.

  Without a host listening (for example `mix nerves.unkernel.run` in a
  terminal), the connection fails and is retried with a growing delay of up
  to #{div(10_000, 1000)} seconds.

  Other processes call `subscribe/1` with a message type. They receive
  `{NervesUnkernel.HostLink, message}` for each message of that type, and
  `{NervesUnkernel.HostLink, :connected}` when a host connects.
  """
  use GenServer
  require Logger

  @port 7100
  @kwbox "/usr/bin/kwbox"
  @max_backoff 10_000

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Send a message (a map with a `\"type\"` key) to the host. Dropped while disconnected."
  @spec send_message(map()) :: :ok
  def send_message(message), do: GenServer.cast(__MODULE__, {:send, message})

  @doc "Receive host messages of `type`, and connection notices."
  @spec subscribe(String.t()) :: :ok
  def subscribe(type), do: GenServer.call(__MODULE__, {:subscribe, type, self()})

  @doc "Whether a host is connected."
  @spec connected?() :: boolean()
  def connected?(), do: GenServer.call(__MODULE__, :connected?)

  @impl GenServer
  def init(_opts) do
    state = %{port: nil, connected: false, subscribers: %{}, backoff: 500}
    {:ok, state, {:continue, :connect}}
  end

  @impl GenServer
  def handle_continue(:connect, state), do: {:noreply, connect(state)}

  @impl GenServer
  def handle_call({:subscribe, type, pid}, _from, state) do
    Process.monitor(pid)
    subscribers = Map.update(state.subscribers, type, [pid], &[pid | &1])
    {:reply, :ok, %{state | subscribers: subscribers}}
  end

  def handle_call(:connected?, _from, state), do: {:reply, state.connected, state}

  @impl GenServer
  def handle_cast({:send, message}, %{port: port, connected: true} = state) do
    Port.command(port, [JSON.encode!(message), ?\n])
    {:noreply, state}
  end

  def handle_cast({:send, _message}, state), do: {:noreply, state}

  @impl GenServer
  def handle_info({port, {:data, {:eol, line}}}, %{port: port} = state) do
    case JSON.decode(line) do
      {:ok, %{"type" => "hello"}} ->
        Logger.debug("NervesUnkernel.HostLink: host connected")
        state = %{state | connected: true, backoff: 500}
        notify_all(state, :connected)
        {:noreply, state}

      {:ok, %{"type" => type} = message} ->
        for pid <- Map.get(state.subscribers, type, []), do: send(pid, {__MODULE__, message})
        {:noreply, state}

      _ ->
        Logger.warning("NervesUnkernel.HostLink: ignoring #{inspect(line)}")
        {:noreply, state}
    end
  end

  def handle_info({port, {:data, {:noeol, _partial}}}, %{port: port} = state), do: {:noreply, state}

  def handle_info({port, {:exit_status, _status}}, %{port: port} = state) do
    if state.connected, do: notify_all(state, :disconnected)
    Process.send_after(self(), :reconnect, state.backoff)
    {:noreply, %{state | port: nil, connected: false, backoff: min(state.backoff * 2, @max_backoff)}}
  end

  def handle_info(:reconnect, state), do: {:noreply, connect(state)}

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    subscribers = Map.new(state.subscribers, fn {type, pids} -> {type, List.delete(pids, pid)} end)
    {:noreply, %{state | subscribers: subscribers}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp connect(state) do
    if File.exists?(@kwbox) do
      # kwbox reports a refused connection on stderr; keep the console quiet.
      port =
        Port.open({:spawn_executable, "/bin/sh"}, [
          :binary,
          :exit_status,
          {:line, 65_536},
          args: ["-c", "exec #{@kwbox} vsock connect #{@port} 2>/dev/null"]
        ])

      %{state | port: port}
    else
      Logger.info("NervesUnkernel.HostLink: #{@kwbox} not found; virtual hardware is off")
      state
    end
  end

  defp notify_all(state, event) do
    for pid <- state.subscribers |> Map.values() |> List.flatten() |> Enum.uniq() do
      send(pid, {__MODULE__, event})
    end
  end
end
