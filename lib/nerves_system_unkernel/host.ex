defmodule NervesSystemUnkernel.Host do
  @moduledoc """
  Runs the Node host tools in `priv/host` (`boot.mjs`) for the
  `mix nerves.unkernel.*` tasks.

  The tools need Node 24.20 or later and the `unkernel` npm package. On first
  use they are copied to a cache directory and installed there with
  `npm ci`, so the system's own directory can stay read-only. The cache
  lives in `$XDG_CACHE_HOME/nerves_system_unkernel` (default
  `~/.cache/nerves_system_unkernel`); `NERVES_UNKERNEL_CACHE_DIR` overrides it.
  """

  # The first Node release with JSPI (WebAssembly.Suspending) on by default.
  @min_node "24.20.0"
  @min_node_text "24.20"
  @tool_files ~w(boot.mjs image.mjs extents.mjs snapshots.mjs preview.mjs nerves-loader.mjs serve.mjs test-loader.mjs
                 package.json package-lock.json web/index.html web/styles.css web/vm-sw.js web/vm-ws.js)

  @doc """
  Run `boot.mjs SUBCOMMAND` with the app's firmware and the remaining args.

  Options in `args`:

    * `--firmware PATH` - the .fw or disk image (default: the app's firmware
      from `mix firmware`)

  All other arguments are passed to `boot.mjs`. Returns the exit status.
  """
  @spec run(String.t(), [String.t()], keyword()) :: non_neg_integer()
  def run(subcommand, args, opts \\ []) do
    {firmware, args} = take_firmware(args)
    firmware = firmware || default_firmware!()

    if not File.exists?(firmware) do
      Mix.raise("""
      Firmware not found: #{firmware}

      Run `MIX_TARGET=unkernel mix firmware` first, or pass --firmware PATH.
      """)
    end

    node = node!()
    dir = install!(node)
    argv = [Path.join(dir, "boot.mjs"), subcommand, Path.expand(firmware) | args]

    if Keyword.get(opts, :tty, false) and tty?() do
      # Node needs the terminal itself (raw mode for the guest console).
      # A Mix port has no terminal, so connect Node to /dev/tty directly.
      {_, status} =
        System.cmd("sh", ["-c", ~s(exec "$0" "$@" </dev/tty >/dev/tty 2>/dev/tty), node | argv])

      status
    else
      {_, status} = System.cmd(node, argv, into: IO.binstream(:stdio, :line), stderr_to_stdout: true)
      status
    end
  end

  @doc "Raise unless the exit status is 0."
  @spec ok!(non_neg_integer(), String.t()) :: :ok
  def ok!(0, _what), do: :ok
  def ok!(status, what), do: Mix.raise("#{what} failed (exit status #{status})")

  defp take_firmware(args) do
    case Enum.split_while(args, &(&1 != "--firmware")) do
      {before, ["--firmware", path | rest]} -> {path, before ++ rest}
      _ -> {nil, args}
    end
  end

  defp default_firmware!() do
    app = Mix.Project.config()[:app] || Mix.raise("Run this task in a Nerves app project")
    Path.join([Mix.Project.build_path(), "nerves", "images", "#{app}.fw"])
  end

  defp tty?() do
    case File.open("/dev/tty", [:read]) do
      {:ok, file} ->
        File.close(file)
        true

      _ ->
        false
    end
  end

  defp node!() do
    node =
      System.find_executable("node") ||
        Mix.raise("Node.js #{@min_node_text} or later is required: `node` is not in PATH")

    {version, 0} = System.cmd(node, ["--version"])
    if Version.compare(version |> String.trim() |> String.trim_leading("v"), @min_node) == :lt do
      Mix.raise("Node.js #{@min_node_text} or later is required, found #{String.trim(version)}")
    end

    node
  end

  defp install!(node) do
    source = source_dir()
    dir = Path.join(cache_root(), "host-" <> content_hash(source))
    marker = Path.join(dir, ".installed")

    if not File.exists?(marker) do
      Mix.shell().info("Installing nerves_system_unkernel host tools in #{dir}")
      File.rm_rf!(dir)

      for file <- @tool_files do
        target = Path.join(dir, file)
        File.mkdir_p!(Path.dirname(target))
        File.cp!(Path.join(source, file), target)
      end

      npm = Path.join(Path.dirname(node), "npm")
      npm = if File.exists?(npm), do: npm, else: System.find_executable("npm")
      npm || Mix.raise("npm is required to install the host tools")

      {out, status} =
        System.cmd(npm, ["ci", "--omit=dev", "--no-audit", "--no-fund"], cd: dir, stderr_to_stdout: true)

      if status != 0, do: Mix.raise("npm ci failed in #{dir}:\n#{out}")
      File.write!(marker, "")
    end

    dir
  end

  defp source_dir() do
    root =
      Mix.Project.deps_paths()[:nerves_system_unkernel] ||
        Path.expand("../..", __DIR__)

    Path.join(root, "priv/host")
  end

  defp cache_root() do
    System.get_env("NERVES_UNKERNEL_CACHE_DIR") ||
      Path.join(System.get_env("XDG_CACHE_HOME") || Path.expand("~/.cache"), "nerves_system_unkernel")
  end

  defp content_hash(source) do
    @tool_files
    |> Enum.reduce(:crypto.hash_init(:sha256), fn file, acc ->
      :crypto.hash_update(acc, [file, 0, File.read!(Path.join(source, file))])
    end)
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end
end
