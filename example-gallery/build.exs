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
#   1. copies the project and adds an :unkernel target that uses this
#      repository's system, and starts the release with -mode interactive
#      (faster boots: modules load when first used); examples.exs can add
#      dependencies (`extra_deps`), target config (`target_config`) and
#      files (`extra_files`);
#   2. runs `mix firmware`;
#   3. boots it with `mix nerves.unkernel.check` until the shell starts;
#   4. snapshots the booted device (`mix nerves.unkernel.snapshot`) for
#      instant starts, and packs the post-snapshot disk with
#      `mix nerves.unkernel.pack` into OUT_DIR/firmware/ (without a
#      snapshot: the fresh firmware).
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

cmd = fn cmd, args, opts ->
  IO.puts("$ #{Enum.join([cmd | args], " ")}")
  env = [{"MIX_TARGET", "unkernel"} | Keyword.get(opts, :env, [])]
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

  # Extra dependencies, for example nerves_unkernel for virtual hardware.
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

built =
  for example <- examples do
    IO.puts("\n== #{example.name}")
    dir = Path.join(work, example.name)
    File.rm_rf!(dir)
    File.cp_r!(Path.join(examples_dir, example.name), dir)
    patch_project.(dir, example)

    cmd!.("mix", ["deps.get"], cd: dir)
    cmd!.("mix", ["firmware"], cd: dir)

    cmd!.(
      "mix",
      ["nerves.unkernel.check", "--expect", example.ready, "--timeout", "300", "--quiet"],
      cd: dir
    )

    # A snapshot of the booted device for instant starts: boot a disk image
    # in place, snapshot it at the shell, and pack that image (it holds the
    # first boot's writes, which the snapshot expects). Without a snapshot
    # (it fails while a program waits on a GPIO interrupt), pack the fresh
    # firmware.
    name = Path.join([out_dir, "firmware", example.name])
    image = Path.join(dir, "snapshot.img")
    snapshot = name <> ".snap.gz"
    cmd!.("mix", ["nerves.unkernel.image", "-o", image], cd: dir)

    snapshot? =
      cmd.(
        "mix",
        ["nerves.unkernel.snapshot", "--firmware", image, "--expect", example.ready, "-o", snapshot],
        cd: dir
      ) == 0

    if snapshot? do
      cmd!.("mix", ["nerves.unkernel.pack", "--firmware", image, "-o", name], cd: dir)
    else
      IO.puts("warning: no snapshot for #{example.name}; it boots on the page")
      File.rm(snapshot)
      cmd!.("mix", ["nerves.unkernel.pack", "-o", name], cd: dir)
    end

    File.rm(image)

    Map.merge(example, %{
      data_bytes: File.stat!(name <> ".data").size,
      firmware: "firmware/#{example.name}",
      snapshot: if(snapshot?, do: "firmware/#{example.name}.snap.gz"),
      snapshot_bytes: if(snapshot?, do: File.stat!(snapshot).size)
    })
  end

# The site: gallery page, boot page, loader and the unkernel web SDK.
host = Path.join(repo, "priv/host")
cmd!.("npm", ["ci", "--no-audit", "--no-fund"], cd: gallery)
sdk = Path.join(gallery, "node_modules/unkernel/dist")
sdk_out = Path.join(out_dir, "unkernel")
File.rm_rf!(sdk_out)
File.mkdir_p!(Path.join(sdk_out, "_chunks"))
File.cp!(Path.join(sdk, "web.mjs"), Path.join(sdk_out, "web.mjs"))

for file <- File.ls!(Path.join(sdk, "_chunks")), String.ends_with?(file, ".mjs") do
  File.cp!(Path.join([sdk, "_chunks", file]), Path.join([sdk_out, "_chunks", file]))
end

File.cp!(Path.join(host, "web/index.html"), Path.join(out_dir, "run.html"))
File.cp!(Path.join(host, "web/styles.css"), Path.join(out_dir, "styles.css"))
File.cp!(Path.join(host, "nerves-loader.mjs"), Path.join(out_dir, "nerves-loader.mjs"))
File.cp!(Path.join(host, "extents.mjs"), Path.join(out_dir, "extents.mjs"))
File.cp!(Path.join(host, "snapshots.mjs"), Path.join(out_dir, "snapshots.mjs"))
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
      "snapshot" => e.snapshot,
      "snapshot_bytes" => e.snapshot_bytes,
      "source" => "https://github.com/nerves-project/nerves_examples/tree/main/#{e.name}"
    }
  end

names = MapSet.new(entries, & &1["name"])
order = Enum.map(Code.eval_file(Path.join(gallery, "examples.exs")) |> elem(0), & &1.name)

all =
  (Enum.reject(previous, &(&1["name"] in names)) ++ entries)
  |> Enum.sort_by(&Enum.find_index(order, fn n -> n == &1["name"] end))

File.write!(index_path, JSON.encode!(%{"examples" => all}))
IO.puts("\nGallery written to #{out_dir} (#{length(all)} examples)")
