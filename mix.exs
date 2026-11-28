defmodule NervesSystemUnkernel.MixProject do
  use Mix.Project

  @github_organization "SteffenDE"
  @app :nerves_system_unkernel
  @source_url "https://github.com/#{@github_organization}/#{@app}"
  @version Path.join(__DIR__, "VERSION")
           |> File.read!()
           |> String.trim()

  # The root file system that `mix firmware` builds for this system.
  #
  # unkernel's kernel has erofs with zstd, but no squashfs, and its lz4
  # decompression fails, so Nerves' default erofs flags (lz4hc) do not work.
  # These match unkernel's own distro images, without -Efragments: with
  # erofs-utils 1.8.6 that produced files that read back corrupted.
  @rootfs_type {:erofs,
                ["-b", "4096", "-C", "131072", "-zzstd,level=15", "-T", "0", "-U",
                 "00000000-0000-0000-0000-000000000000"]}

  def project do
    [
      app: @app,
      version: @version,
      elixir: "~> 1.17",
      compilers: Mix.compilers() ++ [:nerves_package],
      nerves_package: nerves_package(),
      nerves: nerves(),
      description: description(),
      package: package(),
      deps: deps(),
      docs: docs()
    ]
  end

  def application do
    []
  end

  def cli do
    [
      preferred_envs: %{docs: :docs, "hex.build": :docs, "hex.publish": :docs},
      default_target: :target
    ]
  end

  # Nerves 1.x configuration, also used to build the system itself.
  defp nerves_package do
    [
      type: :system,
      artifact_sites: [
        {:github_releases, "#{@github_organization}/#{@app}"}
      ],
      artifact_checksum: true,
      build_runner_opts: build_runner_opts(),
      platform: Nerves.System.BR,
      platform_config: [
        defconfig: "nerves_defconfig"
      ],
      env: [
        {"TARGET_ARCH", "aarch64"},
        {"TARGET_CPU", "cortex_a53"},
        {"TARGET_OS", "linux"},
        {"TARGET_ABI", "gnu"},
        {"TARGET_GCC_FLAGS", "-mabi=lp64 -fstack-protector-strong -mcpu=cortex-a53 -fPIE -pie"}
      ],
      checksum: source_finger_print_files()
    ]
  end

  # Nerves 2.0 build plan: the same system action that Nerves derives from
  # `nerves_package`, plus this system's default root file system type.
  # An app can still override it with `config :nerves, :firmware, rootfs_type: ...`.
  defp nerves do
    pkg = nerves_package()

    [
      config: [rootfs_type: @rootfs_type],
      actions: [
        {Nerves.BuildAction.NervesV1System,
         [
           app: @app,
           artifact_sites: pkg[:artifact_sites],
           package_env: pkg[:env],
           build_runner_opts: pkg[:build_runner_opts],
           artifact_checksum: pkg[:artifact_checksum]
         ]}
      ]
    ]
  end

  defp deps do
    [
      {:nerves, "~> 2.0 or ~> 2.0.0-pre", runtime: false},
      {:nerves_system_br, "1.35.5", runtime: false},
      {:nerves_toolchain_aarch64_nerves_linux_gnu, "~> 15.3.0", runtime: false},
      {:nerves_system_linter, "~> 0.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :docs, runtime: false}
    ]
  end

  defp description do
    "Nerves System - unkernel (Linux on WebAssembly, for browsers and Node)"
  end

  defp docs do
    [
      extras: ["README.md", "CHANGELOG.md"],
      main: "readme",
      source_ref: "v#{@version}",
      source_url: @source_url
    ]
  end

  defp package do
    [
      files: package_files(),
      licenses: ["GPL-2.0-only", "GPL-2.0-or-later"],
      links: %{"GitHub" => @source_url}
    ]
  end

  defp source_finger_print_files do
    [
      "Config.in",
      "config/config.exs",
      "external.mk",
      "fwup-ops.conf",
      "fwup.conf",
      "fwup_include",
      "mix.exs",
      "nerves_defconfig",
      "package",
      "post-build.sh",
      "post-createfs.sh",
      "rootfs_overlay",
      "scripts"
    ]
  end

  defp package_files do
    # lib/ and priv/ hold the mix nerves.unkernel.* tasks and their Node
    # tools. They are not part of the system artifact's checksum, so changing
    # them does not rebuild the system.
    [
      "CHANGELOG.md",
      "checksum.exs",
      "lib",
      "priv/host/*.mjs",
      "priv/host/package.json",
      "priv/host/package-lock.json",
      "priv/host/web",
      "LICENSES",
      "README.md",
      "REUSE.toml",
      "VERSION"
    ] ++ source_finger_print_files()
  end

  defp build_runner_opts() do
    # Download source files first to get download errors right away.
    [make_args: primary_site() ++ ["source", "all", "legal-info"]]
  end

  defp primary_site() do
    case System.get_env("BR2_PRIMARY_SITE") do
      nil -> []
      primary_site -> ["BR2_PRIMARY_SITE=#{primary_site}"]
    end
  end
end
