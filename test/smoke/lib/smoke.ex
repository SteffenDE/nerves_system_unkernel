defmodule Smoke do
  @moduledoc """
  Boot checks for nerves_system_unkernel.

  Prints `SMOKE: ok boots=N` or `SMOKE: fail ...` and powers off. The boot
  counter lives in /root, so a second boot of the same disk image must
  report boots=2.
  """

  @counter "/root/smoke-boots"

  def run() do
    result =
      with :ok <- wait_for_root(30),
           :ok <- check(Nerves.Runtime.KV.get_active("nerves_fw_platform") == "unkernel", "platform"),
           mounts = File.read!("/proc/mounts"),
           :ok <- check(mounts =~ ~r"^/dev/root / erofs "m, "erofs root"),
           :ok <- check(mounts =~ ~r"^/dev/wda3 /root ext4 "m, "ext4 /root") do
        boots = bump_counter()
        "SMOKE: ok boots=#{boots}"
      else
        {:error, reason} -> "SMOKE: fail #{reason}"
      end

    IO.puts(result)
    Nerves.Runtime.poweroff()
  end

  defp wait_for_root(0), do: {:error, "/root not mounted"}

  defp wait_for_root(tries) do
    if File.read!("/proc/mounts") =~ ~r" /root "m do
      :ok
    else
      Process.sleep(1000)
      wait_for_root(tries - 1)
    end
  end

  defp check(true, _what), do: :ok
  defp check(false, what), do: {:error, what}

  defp bump_counter() do
    boots =
      case File.read(@counter) do
        {:ok, text} -> String.to_integer(String.trim(text)) + 1
        {:error, _} -> 1
      end

    File.write!(@counter, "#{boots}\n")
    boots
  end
end
