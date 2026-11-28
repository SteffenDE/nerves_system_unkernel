defmodule NervesUnkernel.GPIO.Handle do
  @moduledoc false
  # An open line of NervesUnkernel.GPIO.Backend.
  defstruct [:line, :ref]

  defimpl Circuits.GPIO.Handle do
    alias NervesUnkernel.GPIO.Server

    def read(h), do: Server.read(h.line)
    def status(h), do: Server.status(h.line)
    def write(h, value), do: Server.write(h.line, h.ref, value)
    def set_direction(h, direction), do: Server.set_direction(h.line, h.ref, direction)
    def set_pull_mode(h, mode), do: Server.set_pull_mode(h.line, h.ref, mode)
    def set_drive_mode(_h, _mode), do: :ok
    def close(h), do: Server.close(h.line, h.ref)

    def set_interrupts(h, trigger, options) do
      receiver = Keyword.get(options, :receiver, self())
      Server.set_interrupts(h.line, h.ref, trigger, receiver)
    end

    def subscribe(h, options) do
      trigger = Keyword.get(options, :trigger, :both)
      receiver = Keyword.get(options, :receiver, self())
      tag = Keyword.get_lazy(options, :tag, &make_ref/0)
      Server.subscribe(h.line, h.ref, trigger, receiver, tag)
    end

    def unsubscribe(h), do: Server.unsubscribe(h.line, h.ref)
  end
end
