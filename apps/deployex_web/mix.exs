defmodule DeployexWeb.MixProject do
  use Mix.Project

  def project do
    [
      app: :deployex_web,
      name: "Deployex Web",
      version: Mix.Shared.version(),
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: Mix.Shared.elixir(),
      elixirc_paths: Mix.Shared.elixirc_paths(),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      test_coverage: Mix.Shared.test_coverage()
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    env_specific_applications =
      if Mix.env() == :dev do
        [:wx, :observer]
      else
        []
      end

    [
      mod: {DeployexWeb.Application, []},
      extra_applications: [:logger, :runtime_tools | env_specific_applications]
    ]
  end

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.0", override: true},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.9"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.5"},
      {:finch, "~> 0.13"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_metrics_prometheus_core, "~> 1.2"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.3"},
      {:bandit, "~> 1.5"},
      {:observer_web, "~> 1.0"},
      # Oban Web for the monitored applications, over a connection to their database
      {:ecto_sql, "~> 3.14"},
      {:postgrex, "~> 0.23.0"},
      {:oban, "~> 2.24"},
      {:oban_web, "~> 2.11"},
      {:assent, "~> 0.3"},
      # The tokens of Cloudflare Access
      {:jose, "~> 1.11"},
      # Static Analysis
      {:mox, "~> 1.0", only: :test},
      {:mock, "~> 0.3.0", only: :test},
      {:sobelow, "~> 0.13", only: [:dev, :test], runtime: false},
      # Application dependencies
      {:foundation, in_umbrella: true},
      {:host, in_umbrella: true},
      {:sentinel, in_umbrella: true},
      {:deployer, in_umbrella: true}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build"],
      "assets.setup": [
        &prefetch_tailwind_binary/1,
        "tailwind.install --if-missing",
        "esbuild.install --if-missing"
      ],
      "assets.build": ["tailwind deployex_web", "esbuild deployex_web"],
      "assets.deploy": [
        &prefetch_tailwind_binary/1,
        "tailwind deployex_web --minify",
        "esbuild deployex_web --minify",
        "phx.digest"
      ],
      precommit: ["compile --warning-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end

  # Tailwind.install/1 fetches its binary over OTP's :ssl stack with a hardcoded `depth: 2`,
  # which rejects the certificate chain some GitHub Releases CDN edges currently serve for
  # tailwindcss's download host (seen as `{bad_cert, max_path_length_reached}` building a
  # release here), even though the same chain validates fine through curl and every other
  # TLS client on the machine. Tailwind.install/1 already skips its own fetch once the
  # binary exists at `Tailwind.bin_path/1` - curling it there first, with the exact URL
  # `Tailwind.install/1` would have used, sidesteps OTP's TLS client for this one dependency
  # without touching tailwind's own code or depending on its unexported `get_url/2`.
  defp prefetch_tailwind_binary(_args) do
    version = Tailwind.configured_version()
    bin_path = Tailwind.bin_path(version)

    unless File.exists?(bin_path) do
      url =
        Tailwind.default_base_url()
        |> String.replace("$version", version)
        |> String.replace("$target", Tailwind.configured_target())

      File.mkdir_p!(Path.dirname(bin_path))

      case System.cmd("curl", ["-fsSL", url, "-o", bin_path]) do
        {_, 0} ->
          File.chmod!(bin_path, 0o755)

        {output, status} ->
          Mix.shell().info("warning: curl prefetch of #{url} failed (#{status}): #{output}")
      end
    end
  end
end
