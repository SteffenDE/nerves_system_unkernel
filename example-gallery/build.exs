# Build the example gallery: nerves_examples projects, built for
# nerves_system_unkernel and packed for static hosting.
#
#   elixir example-gallery/build.exs NERVES_EXAMPLES_DIR OUT_DIR [NAME...]
#
# Needs: NERVES_SYSTEM (an extracted nerves_system_unkernel artifact, until
# the system has releases), fwup, mkfs.erofs with zstd (ci/mkfs.erofs), Node
# 24 and npm. GALLERY_WORK_DIR sets where the projects are built (default: a
# directory in the system temp dir). For each example it:
#
#   1. copies the project (from nerves_examples, or from examples/ in this
#      repository with `local: true`) and adds an :unkernel target that uses this
#      repository's system, and starts the release with -mode interactive
#      (faster boots: modules load when first used); examples.exs can add
#      dependencies (`extra_deps`), target config (`target_config`), files
#      (`extra_files`) and text replacements (`replace`);
#   2. runs `mix firmware`, after the example's host steps (`host_steps`,
#      such as Phoenix's assets.deploy), with the example's `env`;
#   3. boots it with `mix nerves.unkernel.check` until the shell starts,
#      and records the disk blocks the boot read (`--record`);
#   4. packs it with `mix nerves.unkernel.pack --boot` into OUT_DIR/firmware/,
#      with the boot read set at the start of NAME.data;
#   5. boots the packed example over a simulated network once per download
#      mode, full and lazy (measure-fetch.mjs), and reports the bytes each
#      one fetched. GALLERY_MEASURE_FETCH=0 skips this. Gallery links use
#      the lazy mode unless the example sets `fetch: "full"` in examples.exs.
#
# Then it writes the static site to OUT_DIR: the gallery page, the boot page
# from priv/host/web, the loader and the unkernel web SDK.

repo = Path.expand("..", __DIR__)
gallery = __DIR__

{examples_dir, out_dir, only} =
  case System.argv() do
    [examples, out | names] -> {Path.expand(examples), Path.expand(out), names}
    _ -> raise "usage: elixir example-gallery/build.exs NERVES_EXAMPLES_DIR OUT_DIR [NAME...]"
  end

System.get_env("NERVES_SYSTEM") ||
  IO.puts(:stderr, "warning: NERVES_SYSTEM is not set; Nerves will try to download the system")

{examples, _} = Code.eval_file(Path.join(gallery, "examples.exs"))
examples = if only == [], do: examples, else: Enum.filter(examples, &(&1.name in only))
work = System.get_env("GALLERY_WORK_DIR") || Path.join(System.tmp_dir!(), "nerves-unkernel-gallery")
File.mkdir_p!(work)
File.mkdir_p!(Path.join(out_dir, "firmware"))
measure? = System.get_env("GALLERY_MEASURE_FETCH") != "0"

cmd = fn cmd, args, opts ->
  IO.puts("$ #{Enum.join([cmd | args], " ")}")
  env = Map.merge(%{"MIX_TARGET" => "unkernel"}, Map.new(Keyword.get(opts, :env, [])))
  {_, status} = System.cmd(cmd, args, cd: opts[:cd], env: env, into: IO.stream(), stderr_to_stdout: true)
  status
end

cmd! = fn command, args, opts ->
  case cmd.(command, args, opts) do
    0 -> :ok
    status -> raise "#{command} #{Enum.join(args, " ")} failed with exit status #{status}"
  end
end

patch_project = fn dir, example ->
  mix_exs = Path.join(dir, "mix.exs")
  src = File.read!(mix_exs)

  src =
    String.replace(src, ~r/@all_targets \[\n/, "@all_targets [\n    :unkernel,\n", global: false)

  dep =
    ~s({:nerves_system_unkernel, path: "#{repo}", runtime: false, targets: :unkernel, nerves: [compile: true]},\n      )

  src = String.replace(src, ~r/\{:nerves_system_/, dep <> "{:nerves_system_", global: false)

  if not String.contains?(src, ":unkernel,\n") or not String.contains?(src, "nerves_system_unkernel") do
    raise "#{mix_exs}: could not add the :unkernel target"
  end

  # Extra dependencies from examples.exs ("@REPO@" is this repository).
  src =
    Enum.reduce(Map.get(example, :extra_deps, []), src, fn dep, acc ->
      dep = String.replace(dep, "@REPO@", repo)
      String.replace(acc, ~r/\{:nerves_system_unkernel,/, dep <> ",\n      {:nerves_system_unkernel,", global: false)
    end)

  File.write!(mix_exs, src)

  for {path, content} <- Map.get(example, :extra_files, %{}) do
    File.mkdir_p!(Path.dirname(Path.join(dir, path)))
    File.write!(Path.join(dir, path), content)
  end

  for {path, pairs} <- Map.get(example, :replace, %{}), {from, to} <- pairs do
    file = Path.join(dir, path)
    text = File.read!(file)
    if not String.contains?(text, from), do: raise("#{file}: #{inspect(from)} not found")
    File.write!(file, String.replace(text, from, to))
  end

  if config = example[:target_config] do
    File.write!(Path.join(dir, "config/target.exs"), "\n" <> config, [:append])
  end

  vm_args = Path.join(dir, "rel/vm.args.eex")

  if File.exists?(vm_args) do
    File.write!(vm_args, String.replace(File.read!(vm_args), "-mode embedded", "-mode interactive"))
  end

  # The examples' lock files pin other systems; let mix resolve this one.
  File.rm(Path.join(dir, "mix.lock"))
end

# The unkernel SDK: the site ships its web build, measure-fetch.mjs uses it in Node.
cmd!.("npm", ["ci", "--no-audit", "--no-fund"], cd: gallery)

built =
  for example <- examples do
    IO.puts("\n== #{example.name}")
    dir = Path.join(work, example.name)
    File.rm_rf!(dir)
    # Examples in this repository (examples/NAME) are written for this
    # system already: they get no patches, keep their lock file and find the
    # system through NERVES_SYSTEM_UNKERNEL_PATH.
    local = Map.get(example, :local, false)

    if local do
      File.cp_r!(Path.join([repo, "examples", example.name]), dir)
      for d <- ["_build", "deps"], do: File.rm_rf!(Path.join(dir, d))
    else
      File.cp_r!(Path.join(examples_dir, example.name), dir)
      patch_project.(dir, example)
    end

    env = Map.get(example, :env, []) ++ if(local, do: [{"NERVES_SYSTEM_UNKERNEL_PATH", repo}], else: [])

    for args <- Map.get(example, :host_steps, []) do
      cmd!.("mix", args, cd: dir, env: [{"MIX_TARGET", "host"} | env])
    end

    cmd!.("mix", ["deps.get"], cd: dir, env: env)
    cmd!.("mix", ["firmware"], cd: dir, env: env)

    reads = Path.join(work, "#{example.name}.reads.json")

    cmd!.(
      "mix",
      ["nerves.unkernel.check", "--expect", example.ready, "--timeout", "300", "--quiet", "--record", reads],
      cd: dir,
      env: env
    )

    name = Path.join([out_dir, "firmware", example.name])
    cmd!.("mix", ["nerves.unkernel.pack", "-o", name, "--boot", reads], cd: dir, env: env)

    fetch =
      if measure? do
        json = Path.join(work, "#{example.name}.fetch.json")

        cmd!.(
          "node",
          ["measure-fetch.mjs", Path.join(out_dir, "firmware"), example.name, "--expect", example.ready, "--json", json],
          cd: gallery
        )

        JSON.decode!(File.read!(json))
      end

    Map.merge(example, %{
      data_bytes: File.stat!(name <> ".data").size,
      boot_bytes: JSON.decode!(File.read!(name <> ".json"))["boot"],
      firmware: "firmware/#{example.name}",
      measured: fetch
    })
  end

# The download comparison, in the CI job summary when there is one.
mib = fn n -> :erlang.float_to_binary(n / 1_048_576, decimals: 1) end

rows =
  for %{measured: %{"lazy" => lazy} = m} = e <- built, lazy do
    saved = 100 - round(100 * lazy["after"]["bytes"] / m["data_bytes"])

    "| #{e.name} | #{Map.get(e, :fetch, "lazy")} | #{mib.(m["data_bytes"])} | #{mib.(m["full"]["after"]["bytes"])} | " <>
      "#{mib.(lazy["ready"]["bytes"])} | #{mib.(lazy["after"]["bytes"])} (#{lazy["after"]["requests"]} req.) | #{saved}% | " <>
      "#{:erlang.float_to_binary(m["full"]["ready"]["seconds"], decimals: 1)} s / " <>
      "#{:erlang.float_to_binary(lazy["ready"]["seconds"], decimals: 1)} s |"
  end

if rows != [] do
  m = Enum.find_value(built, & &1.measured)

  summary =
    """
    ### Gallery downloads: full vs. lazy

    Each packed example booted in Node from a local server (#{m["network"]["mbit"]} Mbit/s, #{m["network"]["latency_ms"]} ms per request) until its shell, then #{m["settle_s"]} s more. Both modes stream the boot read set first. Full then fetches the rest in the background; lazy fetches only what the guest reads. Saved: lazy after settling vs. all of NAME.data. The boot read set comes from a Node boot like this one, so a browser fetches more in lazy mode when the app does more there (GL, clicks, the preview). Times depend on the runner's CPU.

    | Example | Gallery mode | Data (MiB) | Full after settle (MiB) | Lazy at shell (MiB) | Lazy after settle (MiB) | Saved | Shell full / lazy |
    |---|---|---|---|---|---|---|---|
    #{Enum.join(rows, "\n")}
    """

    IO.puts("\n" <> summary)
    if path = System.get_env("GITHUB_STEP_SUMMARY"), do: File.write!(path, summary, [:append])
  end

# The site: gallery page, boot page, loader and the unkernel web SDK.
host = Path.join(repo, "priv/host")
sdk = Path.join(gallery, "node_modules/unkernel/dist")
sdk_out = Path.join(out_dir, "unkernel")
File.rm_rf!(sdk_out)
File.mkdir_p!(Path.join(sdk_out, "_chunks"))
# The guest GL renderer (virglrenderer in wasm) loads from next to web.mjs.
for file <- ["web.mjs", "virgl.mjs", "virgl.wasm"] do
  File.cp!(Path.join(sdk, file), Path.join(sdk_out, file))
end

for file <- File.ls!(Path.join(sdk, "_chunks")), String.ends_with?(file, ".mjs") do
  File.cp!(Path.join([sdk, "_chunks", file]), Path.join([sdk_out, "_chunks", file]))
end

File.cp!(Path.join(host, "web/index.html"), Path.join(out_dir, "run.html"))
File.cp!(Path.join(host, "web/styles.css"), Path.join(out_dir, "styles.css"))
File.cp!(Path.join(host, "nerves-loader.mjs"), Path.join(out_dir, "nerves-loader.mjs"))
File.cp!(Path.join(host, "extents.mjs"), Path.join(out_dir, "extents.mjs"))
File.cp!(Path.join(host, "snapshots.mjs"), Path.join(out_dir, "snapshots.mjs"))
File.cp!(Path.join(host, "preview.mjs"), Path.join(out_dir, "preview.mjs"))
File.cp!(Path.join(host, "web/vm-sw.js"), Path.join(out_dir, "vm-sw.js"))
File.cp!(Path.join(host, "web/vm-ws.js"), Path.join(out_dir, "vm-ws.js"))
File.cp!(Path.join(gallery, "site/index.html"), Path.join(out_dir, "index.html"))

# Merge with examples built by earlier runs into the same OUT_DIR.
index_path = Path.join(out_dir, "examples.json")

previous =
  case File.read(index_path) do
    {:ok, json} -> JSON.decode!(json)["examples"]
    _ -> []
  end

entries =
  for e <- built do
    %{
      "name" => e.name,
      "title" => e.title,
      "language" => e.language,
      "description" => e.description,
      "firmware" => e.firmware,
      "data_bytes" => e.data_bytes,
      "boot_bytes" => e.boot_bytes,
      "fetch" => Map.get(e, :fetch, "lazy"),
      "preview" => Map.get(e, :preview, false),
      "screen" => Map.get(e, :screen),
      "source" =>
        if(Map.get(e, :local),
          do: "https://github.com/SteffenDE/nerves_system_unkernel/tree/main/examples/#{e.name}",
          else: "https://github.com/nerves-project/nerves_examples/tree/main/#{e.name}"
        )
    }
  end

names = MapSet.new(entries, & &1["name"])
order = Enum.map(Code.eval_file(Path.join(gallery, "examples.exs")) |> elem(0), & &1.name)

all =
  (Enum.reject(previous, &(&1["name"] in names)) ++ entries)
  |> Enum.sort_by(&Enum.find_index(order, fn n -> n == &1["name"] end))

File.write!(index_path, JSON.encode!(%{"examples" => all}))
IO.puts("\nGallery written to #{out_dir} (#{length(all)} examples)")
