defmodule NervesUnkernel.GPIO.Backend do
  @moduledoc """
  A `Circuits.GPIO` backend with virtual GPIO lines shown on the host page.

  Select it in the app's target config:

      config :circuits_gpio, default_backend: NervesUnkernel.GPIO.Backend

  The controller is `"unkernel-gpio"` with #{64} lines, labelled `"GPIO0"` to
  `"GPIO63"`, so `Circuits.GPIO.open(17, :output)` and
  `Circuits.GPIO.open("GPIO17", :output)` both work. The page shows an LED for
  each output and a push button for each input. Pressing a button drives the
  input to its active level: 0 with `:pullup`, otherwise 1.

  Groups of lines (a list of GPIO specs) are not supported.
  """
  @behaviour Circuits.GPIO.Backend

  alias NervesUnkernel.GPIO.Server

  @controller "unkernel-gpio"
  @lines 64

  @doc false
  def controller(), do: @controller

  @doc false
  def line_count(), do: @lines

  @impl Circuits.GPIO.Backend
  def enumerate(_options), do: Enum.map(0..(@lines - 1), &ids/1)

  @impl Circuits.GPIO.Backend
  def identifiers(spec, _options) do
    with {:ok, line} <- resolve(spec), do: {:ok, ids(line)}
  end

  @impl Circuits.GPIO.Backend
  def status(spec, _options) do
    with {:ok, line} <- resolve(spec), do: Server.status(line)
  end

  @impl Circuits.GPIO.Backend
  def open(specs, _direction, _options) when is_list(specs), do: {:error, :unimplemented}

  def open(spec, direction, options) do
    with {:ok, line} <- resolve(spec), do: Server.open(line, spec, direction, options)
  end

  @impl Circuits.GPIO.Backend
  def force_close(spec, _options) do
    with {:ok, line} <- resolve(spec), do: Server.force_close(line)
  end

  @impl Circuits.GPIO.Backend
  def backend_info(), do: %{name: __MODULE__, controller: @controller, lines: @lines}

  defp ids(line), do: %{location: {@controller, line}, controller: @controller, label: "GPIO#{line}"}

  @doc false
  def resolve(line) when is_integer(line) and line >= 0 and line < @lines, do: {:ok, line}
  def resolve({@controller, line}) when is_integer(line), do: resolve(line)
  def resolve({@controller, label}) when is_binary(label), do: resolve(label)

  def resolve("GPIO" <> number) do
    case Integer.parse(number) do
      {line, ""} -> resolve(line)
      _ -> {:error, :not_found}
    end
  end

  def resolve(_spec), do: {:error, :not_found}
end
