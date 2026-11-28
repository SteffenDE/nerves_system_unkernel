defmodule NervesUnkernel.GPIOTest do
  use ExUnit.Case, async: false

  alias Circuits.GPIO
  alias NervesUnkernel.GPIO.Server
  alias NervesUnkernel.HostLink

  # Simulate a message from the host page.
  defp host(message), do: send(Server, {HostLink, Map.put(message, "type", "gpio")})

  defp open(spec, dir, opts \\ []), do: GPIO.open(spec, dir, opts)

  test "outputs keep their value" do
    {:ok, out} = open(17, :output, initial_value: 1)
    assert GPIO.read(out) == 1
    :ok = GPIO.write(out, 0)
    assert GPIO.read(out) == 0
    assert {:ok, %{direction: :output}} = GPIO.status(out)
    GPIO.close(out)
  end

  test "labels and controller tuples resolve" do
    assert {:ok, %{location: {"unkernel-gpio", 5}, label: "GPIO5"}} =
             GPIO.identifiers("GPIO5")

    {:ok, g} = open({"unkernel-gpio", 6}, :output)
    assert {:error, :already_open} = open("GPIO6", :input)
    GPIO.close(g)
    assert {:error, :not_found} = GPIO.identifiers("GPIO64")
  end

  test "a pressed button drives a pull-up input low and interrupts fire" do
    {:ok, input} = open(27, :input)
    :ok = GPIO.set_pull_mode(input, :pullup)
    assert GPIO.read(input) == 1
    :ok = GPIO.set_interrupts(input, :both)

    host(%{"op" => "press", "line" => 27})
    assert_receive {:circuits_gpio, 27, _ts, 0}
    assert GPIO.read(input) == 0

    host(%{"op" => "release", "line" => 27})
    assert_receive {:circuits_gpio, 27, _ts, 1}
    GPIO.close(input)
  end

  test "subscribe delivers maps with the previous value" do
    {:ok, input} = open(4, :input)
    {:ok, ref} = GPIO.subscribe(input, trigger: :rising)
    host(%{"op" => "press", "line" => 4})
    assert_receive {:circuits_gpio, %{ref: ^ref, value: 1, previous_value: 0}}
    host(%{"op" => "release", "line" => 4})
    refute_receive {:circuits_gpio, %{ref: ^ref}}, 50
    GPIO.close(input)
  end

  test "a line closes when its owner exits" do
    task = Task.async(fn -> {:ok, _} = open(9, :output) end)
    Task.await(task)
    # The server handles the owner's DOWN message before this call.
    _ = :sys.get_state(Server)
    {:ok, g} = open(9, :output)
    GPIO.close(g)
  end
end
